import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

struct PhotoDevelopView: View {
    @Bindable var viewModel: DarkroomViewModel
    let offlineOverlay: AnyView

    private enum PhotoDeckMode: String, CaseIterable, Identifiable {
        case grade
        case denoise
        case presets
        case rating
        case crop
        case mask
        case optics

        var id: String { rawValue }

        var title: String {
            switch self {
            case .grade: return "调色"
            case .denoise: return "降噪"
            case .crop: return "裁切"
            case .mask: return "遮罩"
            case .optics: return "镜头"
            case .presets: return "预设"
            case .rating: return "评分"
            }
        }

        var icon: String {
            switch self {
            case .grade: return "slider.horizontal.3"
            case .denoise: return "sparkles"
            case .crop: return "crop.rotate"
            case .mask: return "wand.and.stars"
            case .optics: return "camera.aperture"
            case .presets: return "camera.filters"
            case .rating: return "star.fill"
            }
        }
    }

    @State private var activeDeckMode: PhotoDeckMode = .grade
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var pagingOffset: CGFloat = 0
    @State private var isAnimatingPageCommit: Bool = false
    @State private var brushCursorPoint: CGPoint?
    @State private var boxSelectStartPoint: CGPoint?
    @State private var boxSelectCurrentPoint: CGPoint?
    @State private var isShowingSavePresetAlert: Bool = false
    @State private var isShowingLiquifyStudio: Bool = false
    @State private var isLandscapeInspectorVisible: Bool = true
    @State private var newPresetName: String = ""
    @State private var renamingMaskID: UUID?
    @State private var renamingMaskText: String = ""
    @FocusState private var isRenameMaskFieldFocused: Bool

    @Namespace private var deckModeNamespace
    @Namespace private var gradeSubTabNamespace
    @Namespace private var maskSubTabNamespace

    var body: some View {
        let isEditingAvailable = viewModel.activeClipAvailability == .available && viewModel.activePhotoProxy != nil
        let isBeginnerMode = viewModel.developExperienceMode == .beginner
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            Group {
                if isBeginnerMode {
                    VStack(spacing: 8) {
                        beginnerPhotoHeader
                            .padding(.horizontal, 14)

                        photoCanvas(isLandscape: false, isBeginnerMode: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.horizontal, 12)

                        BeginnerPhotoDevelopDeckView(
                            viewModel: viewModel,
                            isEditingAvailable: isEditingAvailable,
                            onOpenLiquify: { isShowingLiquifyStudio = true },
                            onEnterCrop: {
                                zoomScale = 1.0
                                lastZoomScale = 1.0
                                panOffset = .zero
                                lastPanOffset = .zero
                                viewModel.togglePhotoCropMode(true)
                            },
                            onLeaveCrop: {
                                viewModel.togglePhotoCropMode(false)
                            }
                        )
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                    }
                } else if isLandscape {
                    DevelopLandscapeStudioShell(
                        containerWidth: geo.size.width,
                        activeToolID: activeDeckMode.rawValue,
                        activeToolTitle: activeDeckMode.title,
                        toolItems: photoToolbarItems(isEditingAvailable: isEditingAvailable),
                        isInspectorVisible: $isLandscapeInspectorVisible,
                        onSelectTool: { id in
                            if id == "liquify" {
                                isShowingLiquifyStudio = true
                                return
                            }
                            guard let mode = PhotoDeckMode(rawValue: id) else { return }
                            selectPhotoDeckMode(mode)
                        },
                        canvas: {
                            photoCanvas(isLandscape: true)
                        },
                        topHUD: {
                            photoLandscapeTopHUD
                        },
                        inspectorHeaderAction: {
                            photoDeckContextualAction(isEditingAvailable: isEditingAvailable)
                        },
                        inspectorBody: {
                            photoDeckBody(isEditingAvailable: isEditingAvailable, isLandscape: true)
                        }
                    )
                } else {
                    VStack(spacing: 8) {
                        photoHeader(isLandscape: false)
                            .padding(.horizontal, 14)

                        photoCanvas(isLandscape: false)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.horizontal, 12)

                        photoControlsDeck
                            .padding(.horizontal, 12)
                            .padding(.bottom, 6)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .onChange(of: isLandscape) { _, landscape in
                if landscape && !viewModel.isDevelopDrawerExpanded {
                    viewModel.setDevelopDrawerExpanded(true)
                }
            }
        }
        .onChange(of: viewModel.selectedClipID) { _, _ in
            zoomScale = 1.0
            lastZoomScale = 1.0
            panOffset = .zero
            lastPanOffset = .zero
            if !isAnimatingPageCommit {
                pagingOffset = 0
            }
        }
        .onChange(of: viewModel.isCroppingPhoto) { _, isCropping in
            if !isCropping && activeDeckMode == .crop {
                withAnimation(.developPanelSpring) {
                    activeDeckMode = .grade
                }
            }
        }
        .onChange(of: viewModel.isEditingPhotoMasks) { _, isMasking in
            if !isMasking && activeDeckMode == .mask {
                withAnimation(.developPanelSpring) {
                    activeDeckMode = .grade
                }
            }
        }
        .onChange(of: viewModel.isPaintingMask) { _, painting in
            if !painting {
                brushCursorPoint = nil
                boxSelectStartPoint = nil
                boxSelectCurrentPoint = nil
            }
        }
        .fullScreenCover(isPresented: $isShowingLiquifyStudio) {
            PhotoLiquifyView(viewModel: viewModel)
        }
        .onChange(of: viewModel.brushStyle) { _, _ in
            brushCursorPoint = nil
            boxSelectStartPoint = nil
            boxSelectCurrentPoint = nil
        }
        .task(id: presetThumbTaskKey) {
            guard activeDeckMode == .presets || viewModel.developExperienceMode == .beginner else { return }
            await viewModel.generatePresetThumbnailsForCurrentPhoto()
        }
        .alert("存为自定义预设", isPresented: $isShowingSavePresetAlert) {
            TextField("输入预设名称", text: $newPresetName)
            Button("取消", role: .cancel) {
                newPresetName = ""
            }
            Button("保存") {
                viewModel.saveCurrentGradeAsPreset(name: newPresetName)
                newPresetName = ""
            }
            .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("将当前照片的色彩、曲线、混色器与氛围效果存为可复用预设。")
        }
        .sheet(
            isPresented: $viewModel.isSmartEnhanceSheetPresented,
            onDismiss: { viewModel.handleSmartEnhanceSheetDismissed() }
        ) {
            SmartEnhanceSheetView(viewModel: viewModel)
                .presentationDetents([.height(340)])
                .presentationBackgroundInteraction(.enabled)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $viewModel.isPersonalStyleSheetPresented) {
            PersonalStyleStudioSheetView(
                governance: viewModel.aiGovernance,
                recommendedModelID: viewModel.recommendedPersonalStyleModelForCurrentPhoto()?.model.id,
                onApplyModel: { model, intensity, applyBeautyBody in
                    viewModel.applyPersonalStyleModel(model, intensity: intensity, applyBeautyBody: applyBeautyBody)
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Header

    private var beginnerPhotoHeader: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.switchTab(to: .mediaBin)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)

            DevelopModeSwitchPill(
                mode: viewModel.developExperienceMode,
                isCompact: true
            ) { mode in
                viewModel.setDevelopExperienceMode(mode)
            }

            Spacer(minLength: 4)

            if let posText = viewModel.currentMediaPositionText {
                Text(posText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }

            if viewModel.canExport {
                Button {
                    viewModel.prepareExportSheet()
                } label: {
                    Text("导出")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func photoHeader(isLandscape: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                viewModel.switchTab(to: .mediaBin)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)

            DevelopModeSwitchPill(
                mode: viewModel.developExperienceMode,
                isCompact: true
            ) { mode in
                viewModel.setDevelopExperienceMode(mode)
            }

            Text(viewModel.selectedMediaItem?.filename ?? "照片")
                .font(.caption.weight(.medium))
                .foregroundStyle(VeyoTheme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if let posText = viewModel.currentMediaPositionText {
                Text(posText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }

            if viewModel.activePhotoProxy?.decodeMode == .embeddedPreviewFallback {
                Text("預覽模式")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.warningAmber, in: Capsule())
            }

            if let dimsText = croppedDimensionsBadge {
                Text(dimsText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.surface, in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            } else if let spec = viewModel.activePhotoSpecText {
                Text(spec)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(VeyoTheme.surface, in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            }

            Menu {
                Button {
                    viewModel.copyActivePhotoGrade()
                } label: {
                    Label("复制调色", systemImage: "doc.on.doc")
                }
                Button {
                    viewModel.pasteCopiedPhotoGrade()
                } label: {
                    if let src = viewModel.copiedPhotoGradeSourceName {
                        Label("粘贴调色（\(src)）", systemImage: "doc.on.clipboard")
                    } else {
                        Label("粘贴调色", systemImage: "doc.on.clipboard")
                    }
                }
                .disabled(viewModel.copiedPhotoGrade == nil)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(viewModel.copiedPhotoGrade != nil ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                viewModel.isPersonalStyleSheetPresented = true
            } label: {
                Image(systemName: "wand.and.stars")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(viewModel.aiGovernance.personalModels.isEmpty ? VeyoTheme.textSecondary : VeyoTheme.accent)
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("个性化 AI 风格模型")

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                OrientationManager.shared.toggleManualLandscape(currentlyLandscape: isLandscape)
            } label: {
                Image(systemName: isLandscape ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isLandscape ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(VeyoTheme.controlSurface, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isLandscape ? "切换竖屏" : "切换横屏")

            if isLandscape && viewModel.canExport {
                Button {
                    viewModel.prepareExportSheet()
                } label: {
                    Text("导出")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var croppedDimensionsBadge: String? {
        guard let dims = viewModel.rotatedPhotoDimensions(),
              let proxy = viewModel.activePhotoProxy else {
            return nil
        }
        if viewModel.photoGrade.crop.isCropped {
            let cropped = viewModel.photoGrade.crop.croppedDimensions(sourceWidth: dims.width, sourceHeight: dims.height)
            return "\(proxy.formatBadge) · \(cropped.width)×\(cropped.height)"
        }
        return nil
    }

    private var photoLandscapeTopHUD: some View {
        HStack(spacing: 6) {
            DevelopLandscapeTabSwitcher(
                activeTab: viewModel.activeTab,
                availableTabs: viewModel.availableWorkspaceTabs,
                onSelect: { viewModel.switchTab(to: $0) }
            )

            if let posText = viewModel.currentMediaPositionText {
                DevelopLandscapeMediaStepper(
                    positionText: posText,
                    badgeText: croppedDimensionsBadge ?? viewModel.activePhotoSpecText,
                    hasPrevious: viewModel.hasPreviousMediaItem,
                    hasNext: viewModel.hasNextMediaItem,
                    onPrevious: { viewModel.navigateRelative(offset: -1) },
                    onNext: { viewModel.navigateRelative(offset: 1) }
                )
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Menu {
                    Button {
                        viewModel.copyActivePhotoGrade()
                    } label: {
                        Label("复制调色", systemImage: "doc.on.doc")
                    }
                    Button {
                        viewModel.pasteCopiedPhotoGrade()
                    } label: {
                        if let src = viewModel.copiedPhotoGradeSourceName {
                            Label("粘贴调色（\(src)）", systemImage: "doc.on.clipboard")
                        } else {
                            Label("粘贴调色", systemImage: "doc.on.clipboard")
                        }
                    }
                    .disabled(viewModel.copiedPhotoGrade == nil)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(viewModel.copiedPhotoGrade != nil ? VeyoTheme.accent : VeyoTheme.textPrimary)
                        .frame(width: 26, height: 26)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    OrientationManager.shared.toggleManualLandscape(currentlyLandscape: true)
                } label: {
                    Image(systemName: "rectangle.portrait.rotate")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                        .frame(width: 26, height: 26)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换竖屏")

                if viewModel.canExport {
                    Button {
                        viewModel.prepareExportSheet()
                    } label: {
                        Text("导出")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Canvas (Zoom/Pan/Before-After + Interactive Rule-of-Thirds Crop)

    private func photoCanvas(isLandscape: Bool, isBeginnerMode: Bool = false) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: isLandscape ? 12 : 14, style: .continuous)
                .fill(VeyoTheme.canvas)

            if let previewImage = viewModel.activePhotoPreviewImage {
                GeometryReader { proxy in
                    let imageRect = aspectFitRect(
                        imageSize: previewImage.size,
                        in: proxy.size,
                        padding: viewModel.isCroppingPhoto ? 18 : (isLandscape ? 2 : 6)
                    )
                    let pageStep = proxy.size.width + DevelopPagingPhysics.pageSpacing
                    let isDirectCanvasInteractive = !viewModel.isCroppingPhoto && !viewModel.isSamplingPointColor && !viewModel.isSamplingWhiteBalance && !viewModel.isPaintingMask
                    let currentXOffset: CGFloat = (viewModel.isCroppingPhoto || viewModel.isSamplingPointColor || viewModel.isSamplingWhiteBalance)
                        ? 0
                        : (panOffset.width + (isDirectCanvasInteractive ? pagingOffset : 0))
                    let currentYOffset: CGFloat = (viewModel.isCroppingPhoto || viewModel.isSamplingPointColor || viewModel.isSamplingWhiteBalance)
                        ? 0
                        : panOffset.height

                    ZStack {
                        if isDirectCanvasInteractive, let prevItem = viewModel.previousMediaItem, pagingOffset > 0.5 {
                            DevelopNeighborPreviewCard(
                                item: prevItem,
                                image: viewModel.developPreviewImage(for: prevItem.id),
                                padding: 6
                            )
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .offset(x: pagingOffset - pageStep)
                        }

                        Image(uiImage: previewImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: imageRect.width, height: imageRect.height)
                            .position(x: imageRect.midX, y: imageRect.midY)
                            .scaleEffect((viewModel.isCroppingPhoto || viewModel.isSamplingPointColor || viewModel.isSamplingWhiteBalance) ? 1.0 : zoomScale)
                            .offset(x: currentXOffset, y: currentYOffset)

                        if isDirectCanvasInteractive, let nextItem = viewModel.nextMediaItem, pagingOffset < -0.5 {
                            DevelopNeighborPreviewCard(
                                item: nextItem,
                                image: viewModel.developPreviewImage(for: nextItem.id),
                                padding: 6
                            )
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .offset(x: pagingOffset + pageStep)
                        }

                        if viewModel.isCroppingPhoto, let dims = viewModel.rotatedPhotoDimensions() {
                            RuleOfThirdsCropOverlay(
                                crop: Binding(
                                    get: { viewModel.photoGrade.crop },
                                    set: { viewModel.photoGrade.crop = $0 }
                                ),
                                imageRect: imageRect,
                                aspectRatio: viewModel.photoGrade.cropAspect,
                                sourceAspect: dims.height > 0 ? Double(dims.width) / Double(dims.height) : 1.5,
                                accent: VeyoTheme.accent,
                                onCommit: { committed in
                                    viewModel.updatePhotoCrop(committed)
                                }
                            )
                        } else if viewModel.isSamplingPointColor {
                            PointColorLoupeOverlay(
                                previewImage: previewImage,
                                imageRect: imageRect,
                                containerSize: proxy.size,
                                onSampled: { hsl in
                                    viewModel.addPointColorSwatch(hsl: hsl)
                                }
                            )
                        } else if viewModel.isSamplingWhiteBalance {
                            WhiteBalanceLoupeOverlay(
                                previewImage: previewImage,
                                imageRect: imageRect,
                                containerSize: proxy.size,
                                boundaryWarning: viewModel.whiteBalanceBoundaryWarning,
                                onSampleDebounced: { normalizedPoint in
                                    viewModel.sampleWhiteBalance(at: normalizedPoint, triggerHaptic: false)
                                },
                                onSampleEnded: { normalizedPoint in
                                    viewModel.sampleWhiteBalance(at: normalizedPoint, triggerHaptic: true)
                                }
                            )
                        } else if viewModel.isPaintingMask {
                            BrushCanvasGestureView(
                                zoomScale: $zoomScale,
                                lastZoomScale: $lastZoomScale,
                                panOffset: $panOffset,
                                lastPanOffset: $lastPanOffset,
                                containerSize: proxy.size,
                                onBrushBegan: { screenPt in
                                    if viewModel.brushStyle == .smartBox {
                                        boxSelectStartPoint = screenPt
                                        boxSelectCurrentPoint = screenPt
                                    } else {
                                        brushCursorPoint = screenPt
                                        if let norm = normalizedSourcePoint(
                                            screenPoint: screenPt,
                                            containerSize: proxy.size,
                                            imageRect: imageRect
                                        ) {
                                            viewModel.beginMaskBrushStroke(at: norm)
                                        }
                                    }
                                },
                                onBrushMoved: { screenPt in
                                    if viewModel.brushStyle == .smartBox {
                                        boxSelectCurrentPoint = screenPt
                                    } else {
                                        brushCursorPoint = screenPt
                                        if let norm = normalizedSourcePoint(
                                            screenPoint: screenPt,
                                            containerSize: proxy.size,
                                            imageRect: imageRect
                                        ) {
                                            viewModel.appendMaskBrushPoint(norm)
                                        }
                                    }
                                },
                                onBrushEnded: {
                                    if viewModel.brushStyle == .smartBox {
                                        let start = boxSelectStartPoint
                                        let end = boxSelectCurrentPoint
                                        boxSelectStartPoint = nil
                                        boxSelectCurrentPoint = nil
                                        if let start, let end,
                                           hypot(end.x - start.x, end.y - start.y) >= 10,
                                           let startNorm = normalizedSourcePoint(
                                               screenPoint: start,
                                               containerSize: proxy.size,
                                               imageRect: imageRect
                                           ),
                                           let endNorm = normalizedSourcePoint(
                                               screenPoint: end,
                                               containerSize: proxy.size,
                                               imageRect: imageRect
                                           ) {
                                            viewModel.addMaskSmartBoxStroke(from: startNorm, to: endNorm)
                                        }
                                    } else {
                                        brushCursorPoint = nil
                                        viewModel.endMaskBrushStroke()
                                    }
                                },
                                onBrushTapped: { screenPt in
                                    guard viewModel.brushStyle != .smartBox else { return }
                                    if let norm = normalizedSourcePoint(
                                        screenPoint: screenPt,
                                        containerSize: proxy.size,
                                        imageRect: imageRect
                                    ) {
                                        viewModel.beginMaskBrushStroke(at: norm)
                                        viewModel.endMaskBrushStroke()
                                    }
                                }
                            )
                            .frame(width: proxy.size.width, height: proxy.size.height)

                            if let cursor = brushCursorPoint {
                                let diameter = brushScreenDiameter(imageRect: imageRect)
                                Circle()
                                    .stroke(
                                        viewModel.brushMode == .add ? VeyoTheme.maskOverlay : VeyoTheme.textPrimary,
                                        style: StrokeStyle(
                                            lineWidth: 1.6,
                                            dash: viewModel.brushMode == .subtract ? [5, 4] : []
                                        )
                                    )
                                    .frame(width: diameter, height: diameter)
                                    .position(cursor)
                                    .allowsHitTesting(false)
                            }

                            if viewModel.brushStyle == .smartBox,
                               let start = boxSelectStartPoint,
                               let current = boxSelectCurrentPoint {
                                let boxRect = CGRect(
                                    x: min(start.x, current.x),
                                    y: min(start.y, current.y),
                                    width: abs(current.x - start.x),
                                    height: abs(current.y - start.y)
                                )
                                let boxColor = viewModel.brushMode == .add ? VeyoTheme.accent : VeyoTheme.destructive
                                ZStack {
                                    Rectangle()
                                        .fill(boxColor.opacity(0.14))
                                    Rectangle()
                                        .stroke(
                                            boxColor,
                                            style: StrokeStyle(lineWidth: 1.8, dash: [6, 4])
                                        )
                                }
                                .frame(width: max(2, boxRect.width), height: max(2, boxRect.height))
                                .position(x: boxRect.midX, y: boxRect.midY)
                                .allowsHitTesting(false)
                            }
                        } else if !viewModel.isCroppingPhoto {
                            PhotoCanvasGestureView(
                                zoomScale: $zoomScale,
                                lastZoomScale: $lastZoomScale,
                                panOffset: $panOffset,
                                lastPanOffset: $lastPanOffset,
                                containerSize: proxy.size,
                                imageRect: imageRect,
                                hasPrevious: viewModel.hasPreviousMediaItem,
                                hasNext: viewModel.hasNextMediaItem,
                                isPagingDisabled: isAnimatingPageCommit,
                                onPagingChanged: { dampedX in
                                    pagingOffset = dampedX
                                },
                                onPagingEnded: { rawX, velocityX in
                                    commitPhotoPaging(rawX: rawX, velocityX: velocityX, canvasWidth: proxy.size.width)
                                }
                            )
                            .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                }

                if viewModel.activeClipAvailability == .available && !viewModel.isCroppingPhoto && !viewModel.isSamplingPointColor && !viewModel.isSamplingWhiteBalance && !viewModel.isPaintingMask {
                    if viewModel.isBeforeAfterHeld {
                        VStack {
                            Text("原图")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(VeyoTheme.surface.opacity(0.92), in: Capsule())
                                .overlay(Capsule().stroke(VeyoTheme.accent, lineWidth: 1))
                                .padding(.top, 10)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }

                    VStack {
                        HStack {
                            if viewModel.isVisualizingPointColorRange &&
                                ((activeDeckMode == .grade && viewModel.selectedGradeSubTab == .mixer) ||
                                 (activeDeckMode == .mask && !viewModel.isPaintingMask && viewModel.selectedMaskSubTab == .mixer)) {
                                Text("范围可视化")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(VeyoTheme.onActivePill)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(VeyoTheme.activePill, in: Capsule())
                            } else if zoomScale > 1.05 {
                                Text(String(format: "%.1f×", zoomScale))
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(VeyoTheme.surface.opacity(0.88), in: Capsule())
                                    .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                            }
                            Spacer()
                        }
                        Spacer()
                        HStack(spacing: 8) {
                            if !isLandscape {
                                Text("双指缩放 · 左右滑切换")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(VeyoTheme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(VeyoTheme.surface.opacity(0.85), in: Capsule())
                                    .allowsHitTesting(false)
                            }

                            Spacer()

                            if !isBeginnerMode {
                                Button {
                                    viewModel.togglePhotoHistogram()
                                } label: {
                                    Image(systemName: "chart.bar.xaxis")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(viewModel.isPhotoHistogramVisible ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        .frame(width: 32, height: 32)
                                        .background(
                                            viewModel.isPhotoHistogramVisible
                                                ? VeyoTheme.accent
                                                : VeyoTheme.surface.opacity(0.88),
                                            in: Circle()
                                        )
                                        .overlay(
                                            Circle().stroke(
                                                viewModel.isPhotoHistogramVisible ? VeyoTheme.accent : VeyoTheme.border,
                                                lineWidth: 1
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(viewModel.isPhotoHistogramVisible ? "隐藏直方图" : "显示直方图")
                            }

                            Button {
                                viewModel.toggleBeforeAfter()
                            } label: {
                                Image(systemName: "rectangle.lefthalf.inset.filled")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(viewModel.isBeforeAfterHeld ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                    .frame(width: 32, height: 32)
                                    .background(
                                        viewModel.isBeforeAfterHeld
                                            ? VeyoTheme.accent
                                            : VeyoTheme.surface.opacity(0.88),
                                        in: Circle()
                                    )
                                    .overlay(
                                        Circle().stroke(
                                            viewModel.isBeforeAfterHeld ? VeyoTheme.accent : VeyoTheme.border,
                                            lineWidth: 1
                                        )
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(viewModel.isBeforeAfterHeld ? "退出原图对比" : "对比原图")

                            Button {
                                viewModel.enterFullscreenPreview()
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .frame(width: 32, height: 32)
                                    .background(VeyoTheme.surface.opacity(0.88), in: Circle())
                                    .overlay(Circle().stroke(VeyoTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("全屏预览")
                        }
                    }
                    .padding(10)

                    if !isBeginnerMode && viewModel.isPhotoHistogramVisible {
                        FloatingPhotoHistogramOverlay(
                            histogram: viewModel.activePhotoRGBHistogram,
                            showShadowClipping: viewModel.showShadowClippingWarning,
                            showHighlightClipping: viewModel.showHighlightClippingWarning,
                            onToggleShadowClipping: { viewModel.toggleShadowClippingWarning() },
                            onToggleHighlightClipping: { viewModel.toggleHighlightClippingWarning() }
                        )
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    }
                }
            } else if viewModel.isImporting {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(VeyoTheme.accent)
                    Text("正在解码高像素照片...")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            } else {
                Text("暂无可显示照片")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
            }

            if viewModel.activeClipAvailability == .missing {
                offlineOverlay
            }

            if viewModel.isSamplingPointColor {
                VStack {
                    Text("在画面上按住拖动取色，松手完成")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.surface.opacity(0.92), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
            } else if viewModel.isSamplingWhiteBalance {
                let warning = viewModel.whiteBalanceBoundaryWarning
                VStack {
                    HStack(spacing: 6) {
                        Image(systemName: warning != nil ? "exclamationmark.triangle.fill" : "eyedropper.halffull")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(warning != nil ? VeyoTheme.warningAmber : VeyoTheme.accent)
                        Text(warning?.message ?? "拖动准星对准白色或中性灰区域")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(warning != nil ? VeyoTheme.warningAmber : VeyoTheme.textPrimary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.surface.opacity(0.94), in: Capsule())
                    .overlay(
                        Capsule().stroke(
                            warning != nil ? VeyoTheme.warningAmber.opacity(0.8) : VeyoTheme.border,
                            lineWidth: 1
                        )
                    )
                    .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.16), value: warning)
            } else if viewModel.isPaintingMask {
                VStack {
                    Text(maskBrushHintText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.surface.opacity(0.92), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                        .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
            } else if viewModel.isGeneratingMask {
                VStack {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(VeyoTheme.accent)
                        Text("生成遮罩中…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.surface.opacity(0.92), in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                    .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(viewModel.activeClipAvailability == .missing ? VeyoTheme.warningAmber.opacity(0.75) : VeyoTheme.border, lineWidth: 1)
        )
    }

    private func commitPhotoPaging(rawX: CGFloat, velocityX: CGFloat, canvasWidth: CGFloat) {
        let predictedX = rawX + velocityX * DevelopPagingPhysics.flickLookaheadSeconds
        let dir = DevelopPagingPhysics.commitDirection(
            rawX: rawX,
            predictedX: predictedX,
            canvasWidth: canvasWidth,
            hasPrevious: viewModel.hasPreviousMediaItem,
            hasNext: viewModel.hasNextMediaItem
        )

        guard dir != 0 else {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                pagingOffset = 0
            }
            return
        }

        let targetOffset = dir > 0
            ? -(canvasWidth + DevelopPagingPhysics.pageSpacing)
            : (canvasWidth + DevelopPagingPhysics.pageSpacing)
        isAnimatingPageCommit = true

        withAnimation(.spring(response: 0.26, dampingFraction: 0.90), completionCriteria: .logicallyComplete) {
            pagingOffset = targetOffset
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                viewModel.navigateRelative(offset: dir)
                pagingOffset = 0
                zoomScale = 1.0
                lastZoomScale = 1.0
                panOffset = .zero
                lastPanOffset = .zero
                isAnimatingPageCommit = false
            }
        }
    }

    private func aspectFitRect(imageSize: CGSize, in container: CGSize, padding: CGFloat) -> CGRect {
        let availW = max(10, container.width - padding * 2)
        let availH = max(10, container.height - padding * 2)
        guard imageSize.width > 0, imageSize.height > 0 else {
            return CGRect(x: padding, y: padding, width: availW, height: availH)
        }
        let scale = min(availW / imageSize.width, availH / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        return CGRect(
            x: (container.width - w) * 0.5,
            y: (container.height - h) * 0.5,
            width: w,
            height: h
        )
    }

    // MARK: - Bottom Deck (可收起抽屉：调色 / 裁切 / 评分)

    private var photoControlsDeck: some View {
        let isEditingAvailable = viewModel.activeClipAvailability == .available && viewModel.activePhotoProxy != nil

        return VStack(spacing: viewModel.isDevelopDrawerExpanded ? 10 : 0) {
            if viewModel.isDevelopDrawerExpanded {
                DevelopDrawerGrabber(
                    isExpanded: true,
                    collapsedTitle: "",
                    onSetExpanded: { expanded in
                        withAnimation(.developPanelSpring) {
                            viewModel.setDevelopDrawerExpanded(expanded)
                        }
                    }
                )

                VStack(spacing: 10) {
                    HStack(spacing: 6) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(PhotoDeckMode.allCases) { mode in
                                    let selected = activeDeckMode == mode
                                    Button {
                                        selectPhotoDeckMode(mode)
                                    } label: {
                                        Label(mode.title, systemImage: mode.icon)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 6)
                                            .background {
                                                if selected {
                                                    Capsule()
                                                        .fill(VeyoTheme.activePill)
                                                        .matchedGeometryEffect(id: "photoDeckModePill", in: deckModeNamespace)
                                                } else {
                                                    Capsule()
                                                        .fill(VeyoTheme.controlSurface)
                                                }
                                            }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(mode != .rating && !isEditingAvailable)
                                }
                            }
                        }

                        photoDeckContextualAction(isEditingAvailable: isEditingAvailable)
                    }

                    photoDeckBody(isEditingAvailable: isEditingAvailable, isLandscape: false)
                }
                .clipped()
                .transition(.opacity)
            } else {
                DevelopCollapsedToolbar(
                    items: photoToolbarItems(isEditingAvailable: isEditingAvailable),
                    onSelect: { id in
                        if id == "liquify" {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            isShowingLiquifyStudio = true
                            return
                        }
                        guard let mode = PhotoDeckMode(rawValue: id) else { return }
                        selectPhotoDeckMode(mode)
                        withAnimation(.developPanelSpring) {
                            viewModel.setDevelopDrawerExpanded(true)
                        }
                    },
                    onSwipeUp: {
                        withAnimation(.developPanelSpring) {
                            viewModel.setDevelopDrawerExpanded(true)
                        }
                    }
                )
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, viewModel.isDevelopDrawerExpanded ? 4 : 2)
        .padding(.bottom, viewModel.isDevelopDrawerExpanded ? 12 : 2)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func photoDeckContextualAction(isEditingAvailable: Bool) -> some View {
        if activeDeckMode == .crop {
            Button {
                viewModel.rotatePhoto90Degrees()
            } label: {
                Label("旋转 90°", systemImage: "rotate.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!isEditingAvailable)

            Button("重置") {
                viewModel.resetPhotoCrop()
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(viewModel.photoGrade.hasCropOrRotation ? VeyoTheme.accent : VeyoTheme.textMuted)
            .disabled(!isEditingAvailable || !viewModel.photoGrade.hasCropOrRotation)
        } else if activeDeckMode == .grade && viewModel.selectedGradeSubTab == .basic {
            Button("重置调色") {
                viewModel.resetPhotoBasicParameters()
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(viewModel.photoGrade.hasBasicAdjustments ? VeyoTheme.destructive : VeyoTheme.textMuted)
            .disabled(!isEditingAvailable || !viewModel.photoGrade.hasBasicAdjustments)
        } else if activeDeckMode == .mask && viewModel.isGeneratingMask {
            ProgressView()
                .controlSize(.small)
                .tint(VeyoTheme.accent)
        } else if activeDeckMode == .optics {
            Button("重置镜头") {
                viewModel.resetPhotoLensCorrection()
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(viewModel.photoGrade.hasLensCorrectionAdjustments ? VeyoTheme.destructive : VeyoTheme.textMuted)
            .disabled(!isEditingAvailable || !viewModel.photoGrade.hasLensCorrectionAdjustments)
        } else if activeDeckMode == .denoise {
            Button("重置降噪") {
                viewModel.resetPhotoAIDenoise()
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(viewModel.photoGrade.hasAIDenoiseAdjustments ? VeyoTheme.destructive : VeyoTheme.textMuted)
            .disabled(!isEditingAvailable || !viewModel.photoGrade.hasAIDenoiseAdjustments)
        }
    }

    @ViewBuilder
    private func photoDeckBody(isEditingAvailable: Bool, isLandscape: Bool) -> some View {
        switch activeDeckMode {
        case .grade:
            VStack(spacing: 10) {
                gradeSubTabPicker(
                    selection: viewModel.selectedGradeSubTab,
                    namespace: gradeSubTabNamespace
                ) { subTab in
                    withAnimation(.developPanelSpring) {
                        viewModel.setGradeSubTab(subTab)
                    }
                }

                switch viewModel.selectedGradeSubTab {
                case .basic:
                    basicAdjustmentsSection(
                        value: Binding(
                            get: { viewModel.photoGrade.value(for: viewModel.selectedPhotoParameter) },
                            set: { viewModel.updateSelectedPhotoParameterValue($0) }
                        ),
                        onResetParameter: { viewModel.resetSelectedPhotoParameter() },
                        resetLabel: "重置当前参数",
                        isLandscape: isLandscape,
                        parameterValue: { viewModel.photoGrade.value(for: $0) },
                        onChangeParameter: { param, newVal in
                            viewModel.selectedPhotoParameter = param
                            viewModel.updateSelectedPhotoParameterValue(newVal)
                        },
                        onResetSpecificParameter: { param in
                            viewModel.selectedPhotoParameter = param
                            viewModel.resetSelectedPhotoParameter()
                        },
                        isModified: { abs(viewModel.photoGrade.value(for: $0)) > 0.001 }
                    )
                    .transition(.opacity)
                case .curve:
                    PhotoToneCurvePanelView(
                        toneCurve: Binding(
                            get: { viewModel.photoGrade.toneCurve },
                            set: { viewModel.setGlobalToneCurve($0) }
                        ),
                        activeChannel: $viewModel.selectedCurveChannel,
                        histogram: viewModel.activePhotoHistogram,
                        onCommit: { viewModel.commitPhotoParameterEdit() }
                    )
                    .transition(.opacity)
                case .mixer:
                    PhotoColorMixerPanelView(
                        colorMixer: Binding(
                            get: { viewModel.photoGrade.colorMixer },
                            set: { viewModel.setGlobalColorMixer($0) }
                        ),
                        pointColor: Binding(
                            get: { viewModel.photoGrade.pointColor },
                            set: { viewModel.setGlobalPointColor($0) }
                        ),
                        selectedHSLBand: $viewModel.selectedHSLBand,
                        selectedPointColorID: $viewModel.selectedPointColorID,
                        isSamplingPointColor: viewModel.isSamplingPointColor,
                        isVisualizingPointColorRange: viewModel.isVisualizingPointColorRange,
                        onToggleSamplingPointColor: { viewModel.setSamplingPointColor($0) },
                        onToggleVisualizeRange: { viewModel.toggleVisualizePointColorRange() },
                        onSelectPointColorSwatch: { viewModel.selectPointColorSwatch(id: $0) },
                        onDeletePointColorSwatch: { viewModel.deletePointColorSwatch(id: $0) },
                        onResetPointColor: { viewModel.resetAllPointColor() },
                        onCommit: { viewModel.commitPhotoParameterEdit() }
                    )
                    .transition(.opacity)
                }
            }
            .disabled(!isEditingAvailable)
            .opacity(isEditingAvailable ? 1.0 : 0.45)
            .transition(.opacity)
        case .crop:
            cropToolbar
                .disabled(!isEditingAvailable)
                .opacity(isEditingAvailable ? 1.0 : 0.45)
                .transition(.opacity)
        case .mask:
            maskToolbar(isLandscape: isLandscape)
                .disabled(!isEditingAvailable)
                .opacity(isEditingAvailable ? 1.0 : 0.45)
                .transition(.opacity)
        case .denoise:
            denoiseToolbar
                .disabled(!isEditingAvailable)
                .opacity(isEditingAvailable ? 1.0 : 0.45)
                .transition(.opacity)
        case .optics:
            opticsToolbar
                .disabled(!isEditingAvailable)
                .opacity(isEditingAvailable ? 1.0 : 0.45)
                .transition(.opacity)
        case .presets:
            presetsToolbar(isLandscape: isLandscape)
                .disabled(!isEditingAvailable)
                .opacity(isEditingAvailable ? 1.0 : 0.45)
                .transition(.opacity)
        case .rating:
            DevelopRatingPanelView(
                rating: viewModel.activeItemRating,
                isEnabled: viewModel.selectedClipID != nil,
                onSetRating: { viewModel.setActiveItemRating($0) }
            )
            .transition(.opacity)
        }
    }

    private func photoToolbarItems(isEditingAvailable: Bool) -> [DevelopToolbarItem] {
        let hasGradeChange = viewModel.photoGrade.hasBasicAdjustments
            || viewModel.photoGrade.toneCurve != .default
            || viewModel.photoGrade.colorMixer != .default
            || viewModel.photoGrade.pointColor != .default
        return [
            DevelopToolbarItem(
                id: PhotoDeckMode.grade.rawValue,
                title: "调色",
                icon: "slider.horizontal.3",
                isModified: hasGradeChange,
                isDisabled: !isEditingAvailable
            ),
            DevelopToolbarItem(
                id: PhotoDeckMode.presets.rawValue,
                title: "预设",
                icon: "camera.filters",
                isModified: viewModel.photoGrade.activePresetID != nil,
                isDisabled: !isEditingAvailable
            ),
            DevelopToolbarItem(
                id: PhotoDeckMode.rating.rawValue,
                title: "评分",
                icon: viewModel.activeItemRating > 0 ? "star.fill" : "star",
                isModified: viewModel.activeItemRating > 0,
                isDisabled: viewModel.selectedClipID == nil,
                iconTint: viewModel.activeItemRating > 0 ? VeyoTheme.ratingStar : nil
            ),
            DevelopToolbarItem(
                id: PhotoDeckMode.crop.rawValue,
                title: "裁切",
                icon: "crop.rotate",
                isModified: viewModel.photoGrade.hasCropOrRotation,
                isDisabled: !isEditingAvailable
            ),
            DevelopToolbarItem(
                id: PhotoDeckMode.mask.rawValue,
                title: "遮罩",
                icon: "wand.and.stars",
                isModified: !viewModel.photoGrade.masks.isEmpty,
                isDisabled: !isEditingAvailable
            ),
            DevelopToolbarItem(
                id: "liquify",
                title: "液化",
                icon: "waveform.path",
                isModified: viewModel.photoGrade.hasLiquifyAdjustments,
                isDisabled: !isEditingAvailable
            ),
            DevelopToolbarItem(
                id: PhotoDeckMode.denoise.rawValue,
                title: "降噪",
                icon: "sparkles",
                isModified: viewModel.photoGrade.hasAIDenoiseAdjustments,
                isDisabled: !isEditingAvailable
            ),
            DevelopToolbarItem(
                id: PhotoDeckMode.optics.rawValue,
                title: "镜头",
                icon: "camera.aperture",
                isModified: viewModel.photoGrade.hasLensCorrectionAdjustments,
                isDisabled: !isEditingAvailable
            )
        ]
    }

    private func selectPhotoDeckMode(_ mode: PhotoDeckMode) {
        let didChangeMode = activeDeckMode != mode
        withAnimation(.developPanelSpring) {
            activeDeckMode = mode
            if didChangeMode {
                if viewModel.isSamplingPointColor {
                    viewModel.setSamplingPointColor(false)
                }
                if viewModel.isSamplingWhiteBalance {
                    viewModel.cancelWhiteBalanceEyedropper(restoreSnapshot: true)
                }
                if viewModel.isVisualizingPointColorRange {
                    viewModel.toggleVisualizePointColorRange()
                }
            }
            if mode == .crop {
                zoomScale = 1.0
                lastZoomScale = 1.0
                panOffset = .zero
                lastPanOffset = .zero
                viewModel.togglePhotoCropMode(true)
            } else {
                viewModel.togglePhotoCropMode(false)
            }
            viewModel.setPhotoMaskEditing(mode == .mask)
        }
    }

    private var presetThumbTaskKey: String {
        let clipKey = viewModel.selectedClipID?.uuidString ?? "none"
        let proxyKey = viewModel.activePhotoProxyClipID?.uuidString ?? "loading"
        let crop = viewModel.photoGrade.crop
        let userIDs = viewModel.activeUserPresets.map(\.id).joined(separator: ",")
        let needsThumbs = activeDeckMode == .presets || viewModel.developExperienceMode == .beginner
        return "\(needsThumbs)|\(clipKey)|\(proxyKey)|\(viewModel.photoGrade.rotationQuarterTurns)|\(crop.x)|\(crop.y)|\(crop.width)|\(crop.height)|\(userIDs)"
    }

    private func presetsToolbar(isLandscape: Bool) -> some View {
        let activeID = viewModel.photoGrade.activePresetID
        let hasActivePreset = activeID != nil
        let intensityPercent = Int((viewModel.photoGrade.presetIntensity * 100.0).rounded())
        let thumbs: [String: UIImage] = (viewModel.presetThumbnailsClipID == viewModel.selectedClipID)
            ? viewModel.presetThumbnails
            : [:]

        @ViewBuilder
        var presetCards: some View {
            presetCardButton(
                title: "原图",
                badge: nil,
                thumbnail: thumbs[PhotoPreset.originalID],
                isSelected: activeID == nil,
                systemIcon: nil
            ) {
                viewModel.applyOriginalPreset()
            }

            presetCardButton(
                title: "智能优化",
                badge: nil,
                thumbnail: thumbs[PhotoPreset.autoEnhanceID],
                isSelected: activeID == PhotoPreset.autoEnhanceID,
                systemIcon: "bolt.fill",
                isBusy: viewModel.isComputingAutoEnhance
            ) {
                viewModel.applyAutoEnhancePreset()
            }

            ForEach(viewModel.builtInPresets) { preset in
                presetCardButton(
                    title: preset.name,
                    badge: preset.subtitle,
                    thumbnail: thumbs[preset.id],
                    isSelected: activeID == preset.id,
                    systemIcon: nil
                ) {
                    viewModel.applyPhotoPreset(preset)
                }
            }

            ForEach(viewModel.activeUserPresets) { preset in
                presetCardButton(
                    title: preset.name,
                    badge: "自定",
                    thumbnail: thumbs[preset.id],
                    isSelected: activeID == preset.id,
                    systemIcon: nil
                ) {
                    viewModel.applyPhotoPreset(preset)
                }
                .contextMenu {
                    Button(role: .destructive) {
                        viewModel.deleteUserPreset(id: preset.id)
                    } label: {
                        Label("删除预设", systemImage: "trash")
                    }
                }
            }

            Button {
                newPresetName = ""
                isShowingSavePresetAlert = true
            } label: {
                VStack(spacing: 4) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(VeyoTheme.controlSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                    .foregroundStyle(VeyoTheme.textMuted)
                            )
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(VeyoTheme.accent)
                    }
                    .frame(width: 58, height: 58)

                    Text("存为预设")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(1)
                }
                .frame(width: 62)
            }
            .buttonStyle(.plain)
        }

        return VStack(spacing: 10) {
            if isLandscape {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3),
                    spacing: 10
                ) {
                    presetCards
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        presetCards
                    }
                    .padding(.vertical, 2)
                }
            }

            HStack(spacing: 10) {
                Text("强度")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(hasActivePreset ? VeyoTheme.textSecondary : VeyoTheme.textMuted)

                VeyoPrecisionSlider(
                    value: Binding(
                        get: { hasActivePreset ? viewModel.photoGrade.presetIntensity : 1.0 },
                        set: { viewModel.updatePresetIntensity($0) }
                    ),
                    range: 0.0...1.0,
                    step: 0.01,
                    onEditingChanged: { editing in
                        if !editing {
                            viewModel.commitPhotoParameterEdit()
                        }
                    }
                )
                .disabled(!hasActivePreset)

                Text(hasActivePreset ? "\(intensityPercent)%" : "—")
                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(hasActivePreset ? VeyoTheme.accent : VeyoTheme.textMuted)
                    .frame(width: 38, alignment: .trailing)
            }
            .opacity(hasActivePreset ? 1.0 : 0.45)
        }
    }

    private func presetCardButton(
        title: String,
        badge: String?,
        thumbnail: UIImage?,
        isSelected: Bool,
        systemIcon: String?,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VeyoTheme.canvas)

                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 58, height: 58)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(VeyoTheme.textMuted)
                    }

                    if isBusy {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(VeyoTheme.canvas.opacity(0.65))
                        ProgressView()
                            .controlSize(.small)
                            .tint(VeyoTheme.accent)
                    } else if let systemIcon {
                        Image(systemName: systemIcon)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(5)
                            .background(VeyoTheme.accent, in: Circle())
                    } else if let badge, !badge.isEmpty {
                        VStack {
                            Spacer()
                            HStack {
                                Text(badge)
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(VeyoTheme.canvas.opacity(0.82), in: Capsule())
                                Spacer()
                            }
                            .padding(3)
                        }
                    }
                }
                .frame(width: 58, height: 58)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 2 : 1)
                )

                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .lineLimit(1)
            }
            .frame(width: 62)
        }
        .buttonStyle(.plain)
    }

    private func gradeSubTabPicker(
        selection: PhotoGradeSubTab,
        namespace: Namespace.ID,
        onSelect: @escaping (PhotoGradeSubTab) -> Void
    ) -> some View {
        HStack(spacing: 4) {
            ForEach(PhotoGradeSubTab.allCases) { subTab in
                let selected = selection == subTab
                Button {
                    onSelect(subTab)
                } label: {
                    Text(subTab.title)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(VeyoTheme.activePill)
                                    .matchedGeometryEffect(id: "subTabPill", in: namespace)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(VeyoTheme.canvas.opacity(0.65), in: Capsule())
        .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
    }

    private func basicAdjustmentsSection(
        value: Binding<Double>,
        onResetParameter: @escaping () -> Void,
        resetLabel: String,
        onDragStart: (() -> Void)? = nil,
        isLandscape: Bool = false,
        parameterValue: ((PhotoGradeParameter) -> Double)? = nil,
        onChangeParameter: ((PhotoGradeParameter, Double) -> Void)? = nil,
        onResetSpecificParameter: ((PhotoGradeParameter) -> Void)? = nil,
        isModified: @escaping (PhotoGradeParameter) -> Bool
    ) -> some View {
        let param = viewModel.selectedPhotoParameter
        let activeGroup = param.group
        let currentValue = value.wrappedValue

        return VStack(spacing: isLandscape ? 8 : 10) {
            // 3-Module Switcher: 白平衡 | 色调 | 偏好
            HStack(spacing: 6) {
                ForEach(BasicGradeGroup.allCases) { group in
                    let isSelected = activeGroup == group
                    let groupModified = PhotoGradeParameter.parameters(in: group).contains(where: isModified)
                    Button {
                        if group != activeGroup, let first = PhotoGradeParameter.parameters(in: group).first {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            if group != .whiteBalance && viewModel.isSamplingWhiteBalance {
                                viewModel.cancelWhiteBalanceEyedropper(restoreSnapshot: true)
                            }
                            withAnimation(.developPanelSpring) {
                                viewModel.selectedPhotoParameter = first
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(group.title)
                                .font(.caption2.weight(isSelected ? .bold : .medium))
                            if groupModified {
                                Circle()
                                    .fill(isSelected ? VeyoTheme.onActivePill : VeyoTheme.accent)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if viewModel.isSamplingWhiteBalance && !viewModel.isEditingPhotoMasks && activeGroup == .whiteBalance {
                whiteBalanceEyedropperActionBar
            } else if isLandscape, let parameterValue, let onChangeParameter, let onResetSpecificParameter {
                if activeGroup == .whiteBalance && !viewModel.isEditingPhotoMasks {
                    landscapeWhiteBalanceQuickBar
                }
                VStack(spacing: 7) {
                    ForEach(PhotoGradeParameter.parameters(in: activeGroup)) { item in
                        let itemVal = parameterValue(item)
                        DevelopCompactSliderRow(
                            title: item.title,
                            systemImage: item.systemImage,
                            formattedValue: item.formattedValue(itemVal),
                            isModified: isModified(item),
                            value: Binding(
                                get: { parameterValue(item) },
                                set: { onChangeParameter(item, $0) }
                            ),
                            range: item.range,
                            step: item.step,
                            onEditingChanged: { editing in
                                if editing {
                                    onDragStart?()
                                } else {
                                    viewModel.commitPhotoParameterEdit()
                                }
                            },
                            onReset: { onResetSpecificParameter(item) }
                        )
                    }
                }
            } else {
                HStack {
                    Label(param.title, systemImage: param.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)

                    Spacer()

                    Text(param.formattedValue(currentValue))
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)

                    Button {
                        onResetParameter()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(abs(currentValue) > 0.001 ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .padding(6)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .disabled(abs(currentValue) <= 0.001)
                    .accessibilityLabel(resetLabel)
                }

                VeyoPrecisionSlider(
                    value: value,
                    range: param.range,
                    step: param.step,
                    onEditingChanged: { editing in
                        if editing {
                            onDragStart?()
                        } else {
                            viewModel.commitPhotoParameterEdit()
                        }
                    }
                )

                photoParameterStrip(group: activeGroup, isModified: isModified)
            }
        }
    }

    private var landscapeWhiteBalanceQuickBar: some View {
        let matchedPreset = viewModel.matchedWhiteBalancePreset
        let presetLabel = matchedPreset?.title ?? "自定"
        let presetIcon = matchedPreset?.systemImage ?? "slider.horizontal.3"
        return HStack(spacing: 6) {
            Menu {
                Button {
                    viewModel.applyWhiteBalancePreset(.asShot)
                } label: {
                    Label(PhotoWhiteBalancePreset.asShot.title, systemImage: matchedPreset == .asShot ? "checkmark" : PhotoWhiteBalancePreset.asShot.systemImage)
                }
                Button {
                    viewModel.applyWhiteBalancePreset(.auto)
                } label: {
                    Label(PhotoWhiteBalancePreset.auto.title, systemImage: PhotoWhiteBalancePreset.auto.systemImage)
                }
                Divider()
                ForEach([PhotoWhiteBalancePreset.daylight, .cloudy, .shade, .flash, .tungsten, .fluorescent]) { preset in
                    Button {
                        viewModel.applyWhiteBalancePreset(preset)
                    } label: {
                        Label(preset.title, systemImage: matchedPreset == preset ? "checkmark" : preset.systemImage)
                    }
                }
            } label: {
                Label(presetLabel, systemImage: presetIcon)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.developPanelSpring) {
                    viewModel.beginWhiteBalanceEyedropper()
                }
            } label: {
                Label("白平衡吸管", systemImage: "eyedropper.halffull")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private var whiteBalanceEyedropperActionBar: some View {
        let isModifiedWB = abs(viewModel.photoGrade.temperature) > 0.001 || abs(viewModel.photoGrade.tint) > 0.001
        return VStack(spacing: 10) {
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Image(systemName: PhotoGradeParameter.temperature.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Text("色温")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Text(PhotoGradeParameter.temperature.formattedValue(viewModel.photoGrade.temperature))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)
                }

                Spacer()

                HStack(spacing: 5) {
                    Image(systemName: PhotoGradeParameter.tint.systemImage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Text("色调")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Text(PhotoGradeParameter.tint.formattedValue(viewModel.photoGrade.tint))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            HStack(spacing: 8) {
                Button {
                    withAnimation(.developPanelSpring) {
                        viewModel.cancelWhiteBalanceEyedropper(restoreSnapshot: true)
                    }
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.resetWhiteBalanceToAsShotInEyedropper()
                } label: {
                    Label("原片", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(isModifiedWB ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!isModifiedWB)

                Button {
                    withAnimation(.developPanelSpring) {
                        viewModel.confirmWhiteBalanceEyedropper()
                    }
                } label: {
                    Text("完成")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func photoParameterStrip(
        group: BasicGradeGroup,
        isModified: @escaping (PhotoGradeParameter) -> Bool
    ) -> some View {
        if group == .whiteBalance && !viewModel.isEditingPhotoMasks {
            whiteBalanceSymmetricalStrip(isModified: isModified)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoGradeParameter.parameters(in: group)) { item in
                        photoParameterCard(item: item, isModified: isModified(item))
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func photoParameterCard(item: PhotoGradeParameter, isModified: Bool) -> some View {
        let isSelected = item == viewModel.selectedPhotoParameter
        return Button {
            viewModel.selectedPhotoParameter = item
        } label: {
            VStack(spacing: 4) {
                Image(systemName: item.systemImage)
                    .font(.system(size: 16, weight: .medium))
                Text(item.title)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Circle()
                    .fill(isModified ? VeyoTheme.accent : Color.clear)
                    .frame(width: 4, height: 4)
            }
            .padding(.horizontal, 6)
            .frame(minWidth: 56, minHeight: 54, maxHeight: 54)
            .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
            .background(
                isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func whiteBalanceSymmetricalStrip(
        isModified: @escaping (PhotoGradeParameter) -> Bool
    ) -> some View {
        let matchedPreset = viewModel.matchedWhiteBalancePreset
        let presetLabel = matchedPreset?.title ?? "自定"
        let presetIcon = matchedPreset?.systemImage ?? "slider.horizontal.3"
        let isNonDefaultWB = abs(viewModel.photoGrade.temperature) > 0.001 || abs(viewModel.photoGrade.tint) > 0.001

        return HStack(spacing: 8) {
            // Bottom-Left: Camera White Balance Presets Menu
            Menu {
                Button {
                    viewModel.applyWhiteBalancePreset(.asShot)
                } label: {
                    Label(
                        PhotoWhiteBalancePreset.asShot.title,
                        systemImage: matchedPreset == .asShot ? "checkmark" : PhotoWhiteBalancePreset.asShot.systemImage
                    )
                }

                Button {
                    viewModel.applyWhiteBalancePreset(.auto)
                } label: {
                    Label(PhotoWhiteBalancePreset.auto.title, systemImage: PhotoWhiteBalancePreset.auto.systemImage)
                }

                Divider()

                ForEach([PhotoWhiteBalancePreset.daylight, .cloudy, .shade, .flash, .tungsten, .fluorescent]) { preset in
                    Button {
                        viewModel.applyWhiteBalancePreset(preset)
                    } label: {
                        Label(
                            preset.title,
                            systemImage: matchedPreset == preset ? "checkmark" : preset.systemImage
                        )
                    }
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: presetIcon)
                        .font(.system(size: 16, weight: .medium))
                    Text(presetLabel)
                        .font(.caption2.weight(isNonDefaultWB ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Circle()
                        .fill(isNonDefaultWB ? VeyoTheme.accent : Color.clear)
                        .frame(width: 4, height: 4)
                }
                .padding(.horizontal, 6)
                .frame(width: 58, height: 54)
                .foregroundStyle(isNonDefaultWB ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(isNonDefaultWB ? VeyoTheme.accent.opacity(0.45) : VeyoTheme.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("白平衡预设")

            Spacer(minLength: 4)

            // Center: 色温 & 色调
            HStack(spacing: 8) {
                ForEach(PhotoGradeParameter.parameters(in: .whiteBalance)) { item in
                    photoParameterCard(item: item, isModified: isModified(item))
                }
            }

            Spacer(minLength: 4)

            // Bottom-Right: White Balance Eyedropper
            Button {
                withAnimation(.developPanelSpring) {
                    viewModel.beginWhiteBalanceEyedropper()
                }
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "eyedropper.halffull")
                        .font(.system(size: 16, weight: .medium))
                    Text("吸管")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Circle()
                        .fill(Color.clear)
                        .frame(width: 4, height: 4)
                }
                .padding(.horizontal, 6)
                .frame(width: 58, height: 54)
                .foregroundStyle(VeyoTheme.textPrimary)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("白平衡吸管")
        }
        .padding(.vertical, 2)
    }

    private func maskToolbar(isLandscape: Bool) -> some View {
        VStack(spacing: 10) {
            // Row A: existing mask capsules + Add Mask menu
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.photoGrade.masks) { layer in
                            let selected = layer.id == viewModel.selectedMaskID
                            HStack(spacing: 4) {
                                Image(systemName: layer.kind.systemImage)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(layer.name)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                if layer.isInverted {
                                    Text("反")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(selected ? VeyoTheme.onActivePill.opacity(0.16) : VeyoTheme.canvas.opacity(0.55), in: Capsule())
                                }
                            }
                            .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .opacity(layer.isEnabled ? 1.0 : 0.45)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                selected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                in: Capsule()
                            )
                            .contentShape(Capsule())
                            .onTapGesture {
                                viewModel.selectPhotoMask(id: layer.id)
                            }
                            .onLongPressGesture(minimumDuration: 0.35) {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                viewModel.selectPhotoMask(id: layer.id)
                                renamingMaskText = layer.name
                                renamingMaskID = layer.id
                            }
                            .popover(
                                isPresented: Binding(
                                    get: { renamingMaskID == layer.id },
                                    set: { isPresented in
                                        if !isPresented && renamingMaskID == layer.id {
                                            renamingMaskID = nil
                                            isRenameMaskFieldFocused = false
                                        }
                                    }
                                ),
                                arrowEdge: .bottom
                            ) {
                                maskRenamePopover(for: layer)
                                    .presentationCompactAdaptation(.popover)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }

                Menu {
                    ForEach(PhotoMaskKind.allCases) { kind in
                        Button {
                            viewModel.addPhotoMask(kind: kind)
                        } label: {
                            Label(kind.title, systemImage: kind.systemImage)
                        }
                    }
                } label: {
                    Label("添加遮罩", systemImage: "plus")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .disabled(viewModel.isGeneratingMask)
            }

            if viewModel.photoGrade.masks.isEmpty {
                Text("点击「+ 添加遮罩」，AI 自动识别主体 / 人物 / 背景 / 天空")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else if let layer = viewModel.selectedMaskLayer {
                // Row B: Mask quick actions
                HStack(spacing: 6) {
                    Button {
                        viewModel.toggleMaskOverlayPinned()
                    } label: {
                        Label("遮罩预览", systemImage: viewModel.isMaskOverlayVisible ? "eye.fill" : "eye.slash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(viewModel.isMaskOverlayVisible ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(viewModel.isMaskOverlayVisible ? VeyoTheme.maskOverlay : VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.toggleSelectedMaskInverted()
                    } label: {
                        Label("反选", systemImage: "circle.lefthalf.filled")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(layer.isInverted ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(layer.isInverted ? VeyoTheme.activePill : VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.toggleSelectedMaskEnabled()
                    } label: {
                        Label(layer.isEnabled ? "启用" : "已停用", systemImage: "power")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(layer.isEnabled ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(layer.isEnabled ? VeyoTheme.controlSurface : VeyoTheme.canvas.opacity(0.55), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.developPanelSpring) {
                            viewModel.setMaskBrushMode(!viewModel.isPaintingMask)
                        }
                    } label: {
                        Label("画笔", systemImage: "paintbrush.pointed.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(viewModel.isPaintingMask ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(viewModel.isPaintingMask ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 2)

                    Button {
                        viewModel.deleteSelectedMask()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(VeyoTheme.destructive)
                            .padding(6)
                            .background(VeyoTheme.destructive.opacity(0.15), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除遮罩")
                }

                if viewModel.isPaintingMask {
                    maskBrushToolbar(layer: layer)
                        .transition(.opacity)
                } else {
                    VStack(spacing: 10) {
                        // Row C: Local Basic | Curve | Color Mixer sub-tabs
                        gradeSubTabPicker(
                            selection: viewModel.selectedMaskSubTab,
                            namespace: maskSubTabNamespace
                        ) { subTab in
                            withAnimation(.developPanelSpring) {
                                viewModel.setMaskSubTab(subTab)
                            }
                        }

                        switch viewModel.selectedMaskSubTab {
                        case .basic:
                            basicAdjustmentsSection(
                                value: Binding(
                                    get: { viewModel.selectedMaskLayer?.adjustments.value(for: viewModel.selectedPhotoParameter) ?? 0 },
                                    set: { viewModel.updateSelectedMaskParameterValue($0) }
                                ),
                                onResetParameter: { viewModel.resetSelectedMaskParameter() },
                                resetLabel: "重置当前遮罩参数",
                                onDragStart: { viewModel.beginMaskAdjustmentDrag() },
                                isLandscape: isLandscape,
                                parameterValue: { viewModel.selectedMaskLayer?.adjustments.value(for: $0) ?? 0 },
                                onChangeParameter: { param, newVal in
                                    viewModel.selectedPhotoParameter = param
                                    viewModel.updateSelectedMaskParameterValue(newVal)
                                },
                                onResetSpecificParameter: { param in
                                    viewModel.selectedPhotoParameter = param
                                    viewModel.resetSelectedMaskParameter()
                                },
                                isModified: { abs(layer.adjustments.value(for: $0)) > 0.001 }
                            )
                            .transition(.opacity)
                        case .curve:
                            PhotoToneCurvePanelView(
                                toneCurve: Binding(
                                    get: { viewModel.selectedMaskLayer?.adjustments.toneCurve ?? .default },
                                    set: { viewModel.setSelectedMaskToneCurve($0) }
                                ),
                                activeChannel: $viewModel.selectedCurveChannel,
                                histogram: viewModel.activePhotoHistogram,
                                onCommit: { viewModel.commitPhotoParameterEdit() }
                            )
                            .transition(.opacity)
                        case .mixer:
                            PhotoColorMixerPanelView(
                                colorMixer: Binding(
                                    get: { viewModel.selectedMaskLayer?.adjustments.colorMixer ?? .default },
                                    set: { viewModel.setSelectedMaskColorMixer($0) }
                                ),
                                pointColor: Binding(
                                    get: { viewModel.selectedMaskLayer?.adjustments.pointColor ?? .default },
                                    set: { viewModel.setSelectedMaskPointColor($0) }
                                ),
                                selectedHSLBand: $viewModel.selectedHSLBand,
                                selectedPointColorID: $viewModel.selectedMaskPointColorID,
                                isSamplingPointColor: viewModel.isSamplingPointColor,
                                isVisualizingPointColorRange: viewModel.isVisualizingPointColorRange,
                                onToggleSamplingPointColor: { viewModel.setSamplingPointColor($0) },
                                onToggleVisualizeRange: { viewModel.toggleVisualizePointColorRange() },
                                onSelectPointColorSwatch: { viewModel.selectMaskPointColorSwatch(id: $0) },
                                onDeletePointColorSwatch: { viewModel.deleteMaskPointColorSwatch(id: $0) },
                                onResetPointColor: { viewModel.resetSelectedMaskPointColor() },
                                onCommit: { viewModel.commitPhotoParameterEdit() }
                            )
                            .transition(.opacity)
                        }
                    }
                    .transition(.opacity)
                }
            }
        }
    }

    private func maskRenamePopover(for layer: PhotoMaskLayer) -> some View {
        let canSave = !renamingMaskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: layer.kind.systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                Text("重命名遮罩")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
            }

            TextField("输入遮罩名称", text: $renamingMaskText)
                .font(.subheadline)
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
                .focused($isRenameMaskFieldFocused)
                .submitLabel(.done)
                .onSubmit {
                    commitMaskRename(for: layer.id)
                }

            HStack(spacing: 8) {
                Button("取消") {
                    isRenameMaskFieldFocused = false
                    renamingMaskID = nil
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(VeyoTheme.controlSurface, in: Capsule())
                .buttonStyle(.plain)

                Button("保存") {
                    commitMaskRename(for: layer.id)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(canSave ? VeyoTheme.onAccent : VeyoTheme.textMuted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(canSave ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                .buttonStyle(.plain)
                .disabled(!canSave)
            }
        }
        .padding(12)
        .frame(width: 230)
        .background(VeyoTheme.surface)
        .onAppear {
            isRenameMaskFieldFocused = true
        }
    }

    private func commitMaskRename(for id: UUID) {
        let trimmed = renamingMaskText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        viewModel.renamePhotoMask(id: id, newName: trimmed)
        isRenameMaskFieldFocused = false
        renamingMaskID = nil
    }

    private var maskBrushHintText: String {
        if viewModel.brushStyle == .smartBox {
            return viewModel.brushMode == .add
                ? "单指框选物体智能抠取 · 双指缩放/平移"
                : "单指框选修剪轮廓外毛边 · 双指缩放/平移"
        }
        return "单指涂抹 · 双指缩放/平移（\(viewModel.brushStyle.title)）"
    }

    private func maskBrushToolbar(layer: PhotoMaskLayer) -> some View {
        VStack(spacing: 10) {
            // Row 1: [+ 添加 | - 擦除] + [精细抠 | 智能抠 | 框选] + 完成
            HStack(spacing: 6) {
                HStack(spacing: 2) {
                    ForEach(MaskBrushMode.allCases) { mode in
                        let selected = viewModel.brushMode == mode
                        Button {
                            viewModel.brushMode = mode
                        } label: {
                            Text(mode.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? VeyoTheme.activePill : Color.clear,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.controlSurface, in: Capsule())

                HStack(spacing: 2) {
                    ForEach(MaskBrushStyle.allCases) { style in
                        let selected = viewModel.brushStyle == style
                        Button {
                            viewModel.brushStyle = style
                        } label: {
                            Text(style.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(selected ? VeyoTheme.activePill : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.controlSurface, in: Capsule())

                Spacer(minLength: 2)

                Button {
                    withAnimation(.developPanelSpring) {
                        viewModel.setMaskBrushMode(false)
                    }
                } label: {
                    Text("完成")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Row 2: Size + Feather / Tolerance (or Smart Box Tolerance + tip)
            VStack(spacing: 6) {
                if viewModel.brushStyle == .smartBox {
                    HStack(spacing: 8) {
                        Text("容差")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 32, alignment: .leading)
                        VeyoPrecisionSlider(value: $viewModel.brushTolerance, range: 0.05...1.0, step: 0.01)
                        Text("\(Int((viewModel.brushTolerance * 100).rounded()))%")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 34, alignment: .trailing)
                    }

                    HStack(spacing: 6) {
                        Image(systemName: viewModel.brushMode == .add ? "rectangle.dashed" : "wand.and.rays")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(viewModel.brushMode == .add ? VeyoTheme.accent : VeyoTheme.destructive)
                        Text(viewModel.brushMode == .add
                             ? "单指拖出方框圈住目标，自动沿物体轮廓智能抠取"
                             : "框选边缘毛边，保护物体轮廓内遮罩并清除外部溢出")
                            .font(.caption2)
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.vertical, 2)
                } else {
                    HStack(spacing: 8) {
                        Text("大小")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 32, alignment: .leading)
                        VeyoPrecisionSlider(value: $viewModel.brushRadius, range: 0.01...0.16, step: 0.002)
                        Text("\(Int((viewModel.brushRadius * 1000).rounded()))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 30, alignment: .trailing)
                    }

                    if viewModel.brushStyle == .smart {
                        HStack(spacing: 8) {
                            Text("容差")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .frame(width: 32, alignment: .leading)
                            VeyoPrecisionSlider(value: $viewModel.brushTolerance, range: 0.05...1.0, step: 0.01)
                            Text("\(Int((viewModel.brushTolerance * 100).rounded()))%")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    } else {
                        HStack(spacing: 8) {
                            Text("羽化")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .frame(width: 32, alignment: .leading)
                            VeyoPrecisionSlider(value: $viewModel.brushFeather, range: 0.0...1.0, step: 0.02)
                            Text("\(Int((viewModel.brushFeather * 100).rounded()))%")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            }

            // Row 3: Undo + Clear
            HStack(spacing: 10) {
                Button {
                    viewModel.undoLastMaskStroke()
                } label: {
                    Label("撤销上一笔", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(layer.strokes.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(layer.strokes.isEmpty)

                Button {
                    viewModel.clearSelectedMaskStrokes()
                } label: {
                    Label("清空笔迹", systemImage: "eraser")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(layer.strokes.isEmpty ? VeyoTheme.textMuted : VeyoTheme.destructive)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(layer.strokes.isEmpty)

                Spacer()

                Text("\(layer.strokes.count) 笔")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(VeyoTheme.textSecondary)
            }
        }
    }

    private func normalizedSourcePoint(
        screenPoint: CGPoint,
        containerSize: CGSize,
        imageRect: CGRect
    ) -> MaskNormalizedPoint? {
        guard imageRect.width > 1, imageRect.height > 1, zoomScale > 0.01 else { return nil }
        let unpannedX = screenPoint.x - panOffset.width
        let unpannedY = screenPoint.y - panOffset.height
        let centerX = containerSize.width * 0.5
        let centerY = containerSize.height * 0.5
        let unscaledX = centerX + (unpannedX - centerX) / zoomScale
        let unscaledY = centerY + (unpannedY - centerY) / zoomScale

        let uCrop = min(max(Double((unscaledX - imageRect.minX) / imageRect.width), 0.0), 1.0)
        let vCrop = min(max(Double((unscaledY - imageRect.minY) / imageRect.height), 0.0), 1.0)

        let crop = viewModel.photoGrade.crop
        let uRot = crop.x + uCrop * crop.width
        let vRot = crop.y + vCrop * crop.height

        let turns = ((viewModel.photoGrade.rotationQuarterTurns % 4) + 4) % 4
        let sx: Double
        let sy: Double
        switch turns {
        case 1:
            sx = vRot
            sy = 1.0 - uRot
        case 2:
            sx = 1.0 - uRot
            sy = 1.0 - vRot
        case 3:
            sx = 1.0 - vRot
            sy = uRot
        default:
            sx = uRot
            sy = vRot
        }
        return MaskNormalizedPoint(x: sx, y: sy)
    }

    private func brushScreenDiameter(imageRect: CGRect) -> CGFloat {
        guard let dims = viewModel.rotatedPhotoDimensions(), dims.width > 0 else {
            return max(12, CGFloat(viewModel.brushRadius) * 2.0 * max(imageRect.width, imageRect.height) * zoomScale)
        }
        let cropW = max(0.05, CGFloat(viewModel.photoGrade.crop.width))
        let screenPerPx = imageRect.width / (cropW * CGFloat(dims.width))
        let radiusPx = CGFloat(viewModel.brushRadius) * CGFloat(max(dims.width, dims.height))
        return max(10, radiusPx * 2.0 * screenPerPx * zoomScale)
    }

    private var opticsToolbar: some View {
        let settings = viewModel.photoGrade.lensCorrection
        let meta = viewModel.activePhotoLensMetadata
        let resolved = viewModel.resolvedActiveLensProfile
        let param = viewModel.selectedPhotoLensParameter
        let currentValue = settings.value(for: param)
        let isMatched = resolved.source != .unmatched

        return VStack(spacing: 10) {
            // Row 1: Detected lens EXIF info + Match badge + Manual profile override menu
            HStack(spacing: 8) {
                Image(systemName: "camera.aperture")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isMatched ? VeyoTheme.accent : VeyoTheme.textSecondary)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(resolved.profile?.displayName ?? meta.displayLensName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(resolved.source.badgeText)
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(isMatched ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isMatched ? VeyoTheme.accent : VeyoTheme.controlSurface,
                                in: Capsule()
                            )
                    }

                    if let summary = meta.shootingSummaryText {
                        Text(summary)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(VeyoTheme.textSecondary)
                    } else if let camera = meta.cameraModel, !camera.isEmpty {
                        Text(camera)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Menu {
                    Button {
                        viewModel.selectPhotoLensProfile(id: nil)
                    } label: {
                        if settings.selectedProfileID == nil {
                            Label("自动识别（推荐）", systemImage: "checkmark")
                        } else {
                            Text("自动识别（推荐）")
                        }
                    }

                    Divider()

                    ForEach(PhotoLensProfileDatabase.brandOrder, id: \.self) { brand in
                        Menu(brand) {
                            ForEach(PhotoLensProfileDatabase.profiles(forBrand: brand)) { profile in
                                Button {
                                    viewModel.selectPhotoLensProfile(id: profile.id)
                                } label: {
                                    if settings.selectedProfileID == profile.id {
                                        Label(profile.displayName, systemImage: "checkmark")
                                    } else {
                                        Text(profile.displayName)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(settings.selectedProfileID == nil ? "自动" : "更换")
                            .font(.caption2.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
                }
            }

            // Row 2: Two main optical toggles
            HStack(spacing: 8) {
                Button {
                    viewModel.togglePhotoLensProfileCorrection()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: settings.isProfileCorrectionEnabled ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13, weight: .semibold))
                        Text("启用配置文件校正")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(settings.isProfileCorrectionEnabled ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        settings.isProfileCorrectionEnabled ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.togglePhotoChromaticAberration()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: settings.removeChromaticAberration ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 13, weight: .semibold))
                        Text("移除色差")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(settings.removeChromaticAberration ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        settings.removeChromaticAberration ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }

            // Row 3: Manual fine-tune selector (畸变 / 暗角 / 去紫边/绿边)
            HStack(spacing: 6) {
                ForEach(PhotoLensParameter.allCases) { item in
                    let isSelected = item == param
                    let isModified: Bool = {
                        switch item {
                        case .distortion: return abs(settings.distortionAmount) > 0.001
                        case .vignetting: return abs(settings.vignetteAmount) > 0.001
                        case .defringe: return settings.removeChromaticAberration && abs(settings.defringeStrength - item.defaultValue) > 0.001
                        }
                    }()
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.developPanelSpring) {
                            viewModel.selectedPhotoLensParameter = item
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.title)
                                .font(.caption2.weight(isSelected ? .bold : .medium))
                                .lineLimit(1)
                            if isModified {
                                Circle()
                                    .fill(isSelected ? VeyoTheme.onActivePill : VeyoTheme.accent)
                                    .frame(width: 4, height: 4)
                            }
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Row 4: Active parameter readout + reset + precision slider
            HStack {
                Label(param.title, systemImage: param.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)

                Spacer()

                Text(param.formattedValue(currentValue))
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(VeyoTheme.accent)

                Button {
                    viewModel.resetSelectedPhotoLensParameter()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(abs(currentValue - param.defaultValue) > 0.001 ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .padding(6)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .disabled(abs(currentValue - param.defaultValue) <= 0.001)
                .accessibilityLabel("重置当前镜头参数")
            }

            VeyoPrecisionSlider(
                value: Binding(
                    get: { viewModel.photoGrade.lensCorrection.value(for: viewModel.selectedPhotoLensParameter) },
                    set: { viewModel.updateSelectedPhotoLensParameterValue($0) }
                ),
                range: param.range,
                step: param.step,
                onEditingChanged: { editing in
                    if !editing {
                        viewModel.commitPhotoParameterEdit()
                    }
                }
            )
        }
    }

    private var denoiseToolbar: some View {
        let settings = viewModel.photoGrade.aiDenoise
        let param = viewModel.selectedPhotoAIDenoiseParameter
        let currentValue = settings.value(for: param)
        let slotStatus = viewModel.photoAIDenoiseCoreMLSlotStatus

        return VStack(spacing: 10) {
            // Row 1: Enable toggle + One-tap AI Noise Analysis + CoreML slot badge
            HStack(spacing: 8) {
                Button {
                    viewModel.togglePhotoAIDenoise()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: settings.isEnabled ? "sparkles" : "sparkle")
                            .font(.system(size: 12, weight: .semibold))
                        Text(settings.isEnabled ? "AI 降噪已开启" : "开启 AI 降噪")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(settings.isEnabled ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(settings.isEnabled ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.analyzeActivePhotoNoise()
                } label: {
                    HStack(spacing: 5) {
                        if viewModel.isAnalyzingPhotoNoise {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(VeyoTheme.accent)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        Text(viewModel.isAnalyzingPhotoNoise ? "评估中…" : "AI 噪点评估")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                    .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isAnalyzingPhotoNoise)

                Spacer(minLength: 4)

                // Engine selector menu (GPU / CoreML plugin slot)
                Menu {
                    ForEach(AIDenoiseEngineMode.allCases) { mode in
                        Button {
                            viewModel.setPhotoAIDenoiseEngineMode(mode)
                        } label: {
                            if settings.engineMode == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(settings.engineMode.shortBadge)
                            .font(.caption2.weight(.semibold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }
            }

            // Optional noise analysis summary or CoreML slot hint
            if let analysis = viewModel.photoNoiseAnalysis {
                HStack(spacing: 8) {
                    Text("噪点等级：\(analysis.severityLabel)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.accent)
                    Spacer(minLength: 4)
                    Text(String(format: "亮度 %.0f · 彩噪 %.0f · 暗部 %.1fx", analysis.lumaNoiseScore, analysis.chromaNoiseScore, analysis.shadowNoiseRatio))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if settings.engineMode == .coreML && !slotStatus.isReady {
                HStack(spacing: 6) {
                    Image(systemName: "cpu")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.accent)
                    Text(slotStatus.detailText)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Row 2: Parameter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PhotoAIDenoiseParameter.allCases) { item in
                        let selected = item == param
                        let itemValue = settings.value(for: item)
                        let modified = abs(itemValue - item.defaultValue) > 0.01
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            viewModel.selectedPhotoAIDenoiseParameter = item
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(item.title)
                                    .font(.caption.weight(.semibold))
                                if modified {
                                    Circle()
                                        .fill(selected ? VeyoTheme.onActivePill : VeyoTheme.accent)
                                        .frame(width: 4, height: 4)
                                }
                            }
                            .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                selected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Row 3: Active parameter readout + reset + precision slider
            HStack(spacing: 8) {
                Text(param.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Text(param.formattedValue(currentValue))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
                Spacer()
                if abs(currentValue - param.defaultValue) > 0.01 {
                    Button("重置此项") {
                        viewModel.resetSelectedPhotoAIDenoiseParameter()
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            VeyoPrecisionSlider(
                value: Binding(
                    get: { currentValue },
                    set: { viewModel.updateSelectedPhotoAIDenoiseParameterValue($0) }
                ),
                range: param.range,
                step: param.step,
                onEditingChanged: { editing in
                    if !editing {
                        viewModel.commitPhotoParameterEdit()
                    }
                }
            )
        }
    }

    private var cropToolbar: some View {
        VStack(spacing: 10) {
            HStack {
                if let dims = viewModel.rotatedPhotoDimensions() {
                    let out = viewModel.photoGrade.crop.croppedDimensions(sourceWidth: dims.width, sourceHeight: dims.height)
                    Text("输出尺寸：\(out.width) × \(out.height)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                Spacer()
                Button {
                    activeDeckMode = .grade
                    viewModel.togglePhotoCropMode(false)
                } label: {
                    Text("完成裁切")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PhotoCropAspectRatio.allCases) { aspect in
                        let selected = viewModel.photoGrade.cropAspect == aspect
                        Button {
                            viewModel.setPhotoCropAspect(aspect)
                        } label: {
                            Text(aspect.title)
                                .font(.caption.monospacedDigit().weight(selected ? .bold : .medium))
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(
                                    selected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

// MARK: - Interactive Rule-of-Thirds Draggable Crop Overlay

private struct RuleOfThirdsCropOverlay: View {
    @Binding var crop: NormalizedCropRect
    let imageRect: CGRect
    let aspectRatio: PhotoCropAspectRatio
    let sourceAspect: Double
    let accent: Color
    let onCommit: (NormalizedCropRect) -> Void

    @State private var dragStartCrop: NormalizedCropRect?

    private enum Handle {
        case move
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
    }

    private var cropRectInParent: CGRect {
        CGRect(
            x: imageRect.minX + CGFloat(crop.x) * imageRect.width,
            y: imageRect.minY + CGFloat(crop.y) * imageRect.height,
            width: CGFloat(crop.width) * imageRect.width,
            height: CGFloat(crop.height) * imageRect.height
        )
    }

    var body: some View {
        let rect = cropRectInParent

        ZStack(alignment: .topLeading) {
            // Outside scrim (top, bottom, left, right bands around cutout)
            Color.black.opacity(0.55)
                .frame(width: imageRect.width, height: max(0, rect.minY - imageRect.minY))
                .position(x: imageRect.midX, y: imageRect.minY + max(0, rect.minY - imageRect.minY) * 0.5)
                .allowsHitTesting(false)

            Color.black.opacity(0.55)
                .frame(width: imageRect.width, height: max(0, imageRect.maxY - rect.maxY))
                .position(x: imageRect.midX, y: rect.maxY + max(0, imageRect.maxY - rect.maxY) * 0.5)
                .allowsHitTesting(false)

            Color.black.opacity(0.55)
                .frame(width: max(0, rect.minX - imageRect.minX), height: rect.height)
                .position(x: imageRect.minX + max(0, rect.minX - imageRect.minX) * 0.5, y: rect.midY)
                .allowsHitTesting(false)

            Color.black.opacity(0.55)
                .frame(width: max(0, imageRect.maxX - rect.maxX), height: rect.height)
                .position(x: rect.maxX + max(0, imageRect.maxX - rect.maxX) * 0.5, y: rect.midY)
                .allowsHitTesting(false)

            // Interior pan surface
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .gesture(dragGesture(for: .move))

            // Rule of Thirds 3x3 grid + crisp frame border
            Canvas { context, _ in
                var border = Path()
                border.addRect(rect)
                context.stroke(border, with: .color(VeyoTheme.textPrimary.opacity(0.92)), lineWidth: 1.5)

                var grid = Path()
                for step in [1.0 / 3.0, 2.0 / 3.0] {
                    let gx = rect.minX + rect.width * step
                    grid.move(to: CGPoint(x: gx, y: rect.minY))
                    grid.addLine(to: CGPoint(x: gx, y: rect.maxY))

                    let gy = rect.minY + rect.height * step
                    grid.move(to: CGPoint(x: rect.minX, y: gy))
                    grid.addLine(to: CGPoint(x: rect.maxX, y: gy))
                }
                context.stroke(grid, with: .color(VeyoTheme.textPrimary.opacity(0.38)), lineWidth: 0.8)
            }
            .allowsHitTesting(false)

            // 4 corner handles (34pt hit zone)
            handleKnob(at: CGPoint(x: rect.minX, y: rect.minY), isCorner: true)
                .gesture(dragGesture(for: .topLeft))
            handleKnob(at: CGPoint(x: rect.maxX, y: rect.minY), isCorner: true)
                .gesture(dragGesture(for: .topRight))
            handleKnob(at: CGPoint(x: rect.minX, y: rect.maxY), isCorner: true)
                .gesture(dragGesture(for: .bottomLeft))
            handleKnob(at: CGPoint(x: rect.maxX, y: rect.maxY), isCorner: true)
                .gesture(dragGesture(for: .bottomRight))

            // 4 edge handles
            handleKnob(at: CGPoint(x: rect.midX, y: rect.minY), isCorner: false)
                .gesture(dragGesture(for: .top))
            handleKnob(at: CGPoint(x: rect.midX, y: rect.maxY), isCorner: false)
                .gesture(dragGesture(for: .bottom))
            handleKnob(at: CGPoint(x: rect.minX, y: rect.midY), isCorner: false)
                .gesture(dragGesture(for: .left))
            handleKnob(at: CGPoint(x: rect.maxX, y: rect.midY), isCorner: false)
                .gesture(dragGesture(for: .right))
        }
    }

    private func handleKnob(at point: CGPoint, isCorner: Bool) -> some View {
        ZStack {
            Circle()
                .fill(Color.clear)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
            if isCorner {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(accent)
                    .frame(width: 12, height: 12)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(VeyoTheme.textPrimary, lineWidth: 1.5))
            } else {
                Capsule()
                    .fill(VeyoTheme.textPrimary.opacity(0.9))
                    .frame(width: 10, height: 10)
            }
        }
        .position(point)
    }

    private func dragGesture(for handle: Handle) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStartCrop == nil {
                    dragStartCrop = crop
                }
                guard let start = dragStartCrop, imageRect.width > 1, imageRect.height > 1 else { return }
                let dx = Double(value.translation.width / imageRect.width)
                let dy = Double(value.translation.height / imageRect.height)
                crop = updatedCrop(from: start, handle: handle, dx: dx, dy: dy)
            }
            .onEnded { _ in
                let finalCrop = crop
                dragStartCrop = nil
                onCommit(finalCrop)
            }
    }

    private func updatedCrop(from start: NormalizedCropRect, handle: Handle, dx: Double, dy: Double) -> NormalizedCropRect {
        let minSpan = 0.10
        if handle == .move {
            let newX = min(max(start.x + dx, 0.0), 1.0 - start.width)
            let newY = min(max(start.y + dy, 0.0), 1.0 - start.height)
            return NormalizedCropRect(x: newX, y: newY, width: start.width, height: start.height)
        }

        var left = start.x
        var right = start.x + start.width
        var top = start.y
        var bottom = start.y + start.height

        switch handle {
        case .topLeft:
            left = min(max(0.0, start.x + dx), right - minSpan)
            top = min(max(0.0, start.y + dy), bottom - minSpan)
        case .topRight:
            right = max(min(1.0, (start.x + start.width) + dx), left + minSpan)
            top = min(max(0.0, start.y + dy), bottom - minSpan)
        case .bottomLeft:
            left = min(max(0.0, start.x + dx), right - minSpan)
            bottom = max(min(1.0, (start.y + start.height) + dy), top + minSpan)
        case .bottomRight:
            right = max(min(1.0, (start.x + start.width) + dx), left + minSpan)
            bottom = max(min(1.0, (start.y + start.height) + dy), top + minSpan)
        case .left:
            left = min(max(0.0, start.x + dx), right - minSpan)
        case .right:
            right = max(min(1.0, (start.x + start.width) + dx), left + minSpan)
        case .top:
            top = min(max(0.0, start.y + dy), bottom - minSpan)
        case .bottom:
            bottom = max(min(1.0, (start.y + start.height) + dy), top + minSpan)
        case .move:
            break
        }

        var w = right - left
        var h = bottom - top

        // Enforce locked aspect ratio if non-free
        if let targetRatio = aspectRatio.numericRatio(sourceAspect: sourceAspect), targetRatio > 0, sourceAspect > 0 {
            let normRatio = targetRatio / sourceAspect
            switch handle {
            case .top, .bottom:
                w = min(h * normRatio, 1.0)
                h = w / normRatio
                let centerX = start.x + start.width * 0.5
                left = min(max(0.0, centerX - w * 0.5), 1.0 - w)
                if handle == .top {
                    top = max(0.0, bottom - h)
                }
            default:
                h = w / normRatio
                let maxAllowedH: Double = (handle == .topLeft || handle == .topRight) ? bottom : (1.0 - top)
                if h > maxAllowedH {
                    h = maxAllowedH
                    w = h * normRatio
                    if handle == .topLeft || handle == .bottomLeft || handle == .left {
                        left = max(0.0, right - w)
                    }
                }
                if handle == .topLeft || handle == .topRight {
                    top = max(0.0, bottom - h)
                }
            }
        }

        return NormalizedCropRect(x: left, y: top, width: w, height: h)
    }
}

// MARK: - Dual-Touch Brush Canvas Overlay (1-Finger Paint, 2-Finger Zoom/Pan)

private struct BrushCanvasGestureView: UIViewRepresentable {
    @Binding var zoomScale: CGFloat
    @Binding var lastZoomScale: CGFloat
    @Binding var panOffset: CGSize
    @Binding var lastPanOffset: CGSize
    let containerSize: CGSize
    let onBrushBegan: (CGPoint) -> Void
    let onBrushMoved: (CGPoint) -> Void
    let onBrushEnded: () -> Void
    let onBrushTapped: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let singlePan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSinglePan(_:)))
        singlePan.minimumNumberOfTouches = 1
        singlePan.maximumNumberOfTouches = 1
        singlePan.delegate = context.coordinator

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTouchesRequired = 1
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: singlePan)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator

        let twoFingerPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = context.coordinator

        context.coordinator.singlePan = singlePan
        context.coordinator.pinch = pinch
        context.coordinator.twoFingerPan = twoFingerPan

        view.addGestureRecognizer(singlePan)
        view.addGestureRecognizer(singleTap)
        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(twoFingerPan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: BrushCanvasGestureView
        weak var singlePan: UIPanGestureRecognizer?
        weak var pinch: UIPinchGestureRecognizer?
        weak var twoFingerPan: UIPanGestureRecognizer?
        private var isStrokeActive = false

        init(_ parent: BrushCanvasGestureView) {
            self.parent = parent
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            let isNavA = (gestureRecognizer === pinch || gestureRecognizer === twoFingerPan)
            let isNavB = (otherGestureRecognizer === pinch || otherGestureRecognizer === twoFingerPan)
            return isNavA && isNavB
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, let view = gesture.view else { return }
            parent.onBrushTapped(gesture.location(in: view))
        }

        @objc func handleSinglePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                guard gesture.numberOfTouches == 1 else { return }
                isStrokeActive = true
                parent.onBrushBegan(gesture.location(in: view))
            case .changed:
                guard isStrokeActive else { return }
                if gesture.numberOfTouches != 1 {
                    isStrokeActive = false
                    parent.onBrushEnded()
                    return
                }
                parent.onBrushMoved(gesture.location(in: view))
            case .ended, .cancelled, .failed:
                if isStrokeActive {
                    isStrokeActive = false
                    parent.onBrushEnded()
                }
            default:
                break
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                if isStrokeActive {
                    isStrokeActive = false
                    parent.onBrushEnded()
                }
            case .changed:
                let next = min(max(parent.lastZoomScale * gesture.scale, 1.0), 5.0)
                parent.zoomScale = next
                if next <= 1.01 {
                    parent.panOffset = .zero
                } else {
                    parent.panOffset = clampedPan(parent.panOffset, for: next)
                }
            case .ended, .cancelled, .failed:
                if parent.zoomScale <= 1.02 {
                    parent.zoomScale = 1.0
                    parent.lastZoomScale = 1.0
                    parent.panOffset = .zero
                    parent.lastPanOffset = .zero
                } else {
                    parent.lastZoomScale = parent.zoomScale
                    parent.lastPanOffset = parent.panOffset
                }
            default:
                break
            }
        }

        @objc func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                if isStrokeActive {
                    isStrokeActive = false
                    parent.onBrushEnded()
                }
            case .changed:
                guard parent.zoomScale > 1.02 else { return }
                let delta = gesture.translation(in: view)
                let next = CGSize(
                    width: parent.lastPanOffset.width + delta.x,
                    height: parent.lastPanOffset.height + delta.y
                )
                parent.panOffset = clampedPan(next, for: parent.zoomScale)
            case .ended, .cancelled, .failed:
                parent.lastPanOffset = parent.panOffset
            default:
                break
            }
        }

        private func clampedPan(_ offset: CGSize, for zoom: CGFloat) -> CGSize {
            let maxX = max(0, parent.containerSize.width * (zoom - 1.0) * 0.5)
            let maxY = max(0, parent.containerSize.height * (zoom - 1.0) * 0.5)
            return CGSize(
                width: min(max(offset.width, -maxX), maxX),
                height: min(max(offset.height, -maxY), maxY)
            )
        }
    }
}

// MARK: - Shared 3-Slot Paging Physics & Neighbor Preview Card

enum DevelopPagingPhysics {
    static let pageSpacing: CGFloat = 16
    static let edgeDamping: CGFloat = 0.28
    static let commitThresholdFraction: CGFloat = 0.20
    static let maxCommitThreshold: CGFloat = 88
    static let flickLookaheadSeconds: CGFloat = 0.22

    static func dampedOffset(rawX: CGFloat, hasPrevious: Bool, hasNext: Bool) -> CGFloat {
        if rawX > 0 && !hasPrevious {
            return rawX * edgeDamping
        }
        if rawX < 0 && !hasNext {
            return rawX * edgeDamping
        }
        return rawX
    }

    static func commitDirection(
        rawX: CGFloat,
        predictedX: CGFloat,
        canvasWidth: CGFloat,
        hasPrevious: Bool,
        hasNext: Bool
    ) -> Int {
        let threshold = min(maxCommitThreshold, max(40, canvasWidth * commitThresholdFraction))
        if (rawX < -threshold || predictedX < -threshold) && hasNext {
            return 1
        }
        if (rawX > threshold || predictedX > threshold) && hasPrevious {
            return -1
        }
        return 0
    }
}

struct DevelopNeighborPreviewCard: View {
    let item: MediaBinItem
    let image: UIImage?
    let padding: CGFloat
    var backgroundColor: Color = VeyoTheme.canvas

    var body: some View {
        ZStack {
            backgroundColor

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(padding)
            } else {
                ProgressView()
                    .tint(VeyoTheme.accent)
            }

            if item.assetType == .video {
                Image(systemName: "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .frame(width: 52, height: 52)
                    .background(VeyoTheme.surface.opacity(0.75), in: Circle())
                    .overlay(Circle().stroke(VeyoTheme.border, lineWidth: 1))
            }
        }
        .clipped()
        .allowsHitTesting(false)
    }
}

// MARK: - Photo Canvas Gesture Overlay (1/2-Finger Pan, Anchor Pinch-Zoom, Interactive 1:1 Paging)

struct PhotoCanvasGestureView: UIViewRepresentable {
    @Binding var zoomScale: CGFloat
    @Binding var lastZoomScale: CGFloat
    @Binding var panOffset: CGSize
    @Binding var lastPanOffset: CGSize
    let containerSize: CGSize
    let imageRect: CGRect
    let hasPrevious: Bool
    let hasNext: Bool
    let isPagingDisabled: Bool
    let onPagingChanged: (CGFloat) -> Void
    let onPagingEnded: (CGFloat, CGFloat) -> Void
    var onSingleTap: (() -> Void)? = nil
    var onSwipeDownDismiss: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = context.coordinator

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.delegate = context.coordinator

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1

        context.coordinator.pinch = pinch
        context.coordinator.pan = pan

        view.addGestureRecognizer(pinch)
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(doubleTap)

        if onSingleTap != nil {
            let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
            singleTap.numberOfTapsRequired = 1
            singleTap.numberOfTouchesRequired = 1
            singleTap.require(toFail: doubleTap)
            view.addGestureRecognizer(singleTap)
        }

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PhotoCanvasGestureView
        weak var pinch: UIPinchGestureRecognizer?
        weak var pan: UIPanGestureRecognizer?

        private var lastPanTouchCount = 0
        private var panStartedUnzoomedSingleFinger = false
        private var pagingAxisLocked = false
        private var verticalDismissCandidate = false
        private var unzoomedSwipeTranslation: CGSize = .zero

        init(_ parent: PhotoCanvasGestureView) {
            self.parent = parent
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            let isA = (gestureRecognizer === pinch || gestureRecognizer === pan)
            let isB = (otherGestureRecognizer === pinch || otherGestureRecognizer === pan)
            return isA && isB
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            parent.onSingleTap?()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended, parent.zoomScale > 1.01 else { return }
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                parent.zoomScale = 1.0
                parent.lastZoomScale = 1.0
                parent.panOffset = .zero
                parent.lastPanOffset = .zero
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                panStartedUnzoomedSingleFinger = false
                if pagingAxisLocked {
                    pagingAxisLocked = false
                    parent.onPagingEnded(0, 0)
                }
                verticalDismissCandidate = false
                gesture.scale = 1.0
            case .changed:
                guard gesture.numberOfTouches >= 2 else {
                    gesture.scale = 1.0
                    return
                }
                let scaleDelta = gesture.scale
                gesture.scale = 1.0

                let oldScale = parent.zoomScale
                let nextScale = min(max(oldScale * scaleDelta, 1.0), 5.0)
                let ratio = oldScale > 0.001 ? nextScale / oldScale : 1.0

                parent.zoomScale = nextScale
                parent.lastZoomScale = nextScale

                if nextScale <= 1.01 {
                    parent.panOffset = .zero
                    parent.lastPanOffset = .zero
                } else {
                    let center = CGPoint(x: parent.containerSize.width * 0.5, y: parent.containerSize.height * 0.5)
                    let anchor = gesture.location(in: view)
                    let relX = anchor.x - center.x
                    let relY = anchor.y - center.y
                    let nextOffset = CGSize(
                        width: parent.panOffset.width * ratio + relX * (1.0 - ratio),
                        height: parent.panOffset.height * ratio + relY * (1.0 - ratio)
                    )
                    let clamped = clampedPan(nextOffset, for: nextScale)
                    parent.panOffset = clamped
                    parent.lastPanOffset = clamped
                }
            case .ended, .cancelled, .failed:
                if parent.zoomScale <= 1.01 {
                    parent.zoomScale = 1.0
                    parent.lastZoomScale = 1.0
                    parent.panOffset = .zero
                    parent.lastPanOffset = .zero
                } else {
                    let clamped = clampedPan(parent.panOffset, for: parent.zoomScale)
                    parent.panOffset = clamped
                    parent.lastPanOffset = clamped
                    parent.lastZoomScale = parent.zoomScale
                }
            default:
                break
            }
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            switch gesture.state {
            case .began:
                lastPanTouchCount = gesture.numberOfTouches
                panStartedUnzoomedSingleFinger = (
                    parent.zoomScale <= 1.01 &&
                    gesture.numberOfTouches == 1 &&
                    !parent.isPagingDisabled
                )
                pagingAxisLocked = false
                verticalDismissCandidate = false
                unzoomedSwipeTranslation = .zero
                gesture.setTranslation(.zero, in: view)
            case .changed:
                let touchCount = gesture.numberOfTouches
                let delta = gesture.translation(in: view)
                gesture.setTranslation(.zero, in: view)

                if touchCount != lastPanTouchCount {
                    lastPanTouchCount = touchCount
                    if touchCount != 1 {
                        panStartedUnzoomedSingleFinger = false
                        if pagingAxisLocked {
                            pagingAxisLocked = false
                            parent.onPagingEnded(0, 0)
                        }
                        verticalDismissCandidate = false
                    }
                    return
                }

                if parent.zoomScale > 1.01 {
                    panStartedUnzoomedSingleFinger = false
                    if pagingAxisLocked {
                        pagingAxisLocked = false
                        parent.onPagingEnded(0, 0)
                    }
                    let next = CGSize(
                        width: parent.panOffset.width + delta.x,
                        height: parent.panOffset.height + delta.y
                    )
                    let clamped = clampedPan(next, for: parent.zoomScale)
                    parent.panOffset = clamped
                    parent.lastPanOffset = clamped
                } else if panStartedUnzoomedSingleFinger && touchCount == 1 {
                    unzoomedSwipeTranslation.width += delta.x
                    unzoomedSwipeTranslation.height += delta.y

                    if !pagingAxisLocked && !verticalDismissCandidate {
                        let dist = hypot(unzoomedSwipeTranslation.width, unzoomedSwipeTranslation.height)
                        if dist > 6 {
                            if abs(unzoomedSwipeTranslation.width) > abs(unzoomedSwipeTranslation.height) * 0.90 {
                                pagingAxisLocked = true
                            } else if parent.onSwipeDownDismiss != nil,
                                      unzoomedSwipeTranslation.height > 0,
                                      abs(unzoomedSwipeTranslation.height) > abs(unzoomedSwipeTranslation.width) * 1.15 {
                                verticalDismissCandidate = true
                            } else {
                                panStartedUnzoomedSingleFinger = false
                            }
                        }
                    }

                    if pagingAxisLocked {
                        let damped = DevelopPagingPhysics.dampedOffset(
                            rawX: unzoomedSwipeTranslation.width,
                            hasPrevious: parent.hasPrevious,
                            hasNext: parent.hasNext
                        )
                        parent.onPagingChanged(damped)
                    }
                } else {
                    panStartedUnzoomedSingleFinger = false
                }
            case .ended:
                if pagingAxisLocked && parent.zoomScale <= 1.01 {
                    let velocityX = gesture.velocity(in: view).x
                    parent.onPagingEnded(unzoomedSwipeTranslation.width, velocityX)
                } else if verticalDismissCandidate &&
                            parent.zoomScale <= 1.01 &&
                            unzoomedSwipeTranslation.height > 90 &&
                            abs(unzoomedSwipeTranslation.height) > abs(unzoomedSwipeTranslation.width) * 1.4 {
                    parent.onSwipeDownDismiss?()
                }
                lastPanTouchCount = 0
                panStartedUnzoomedSingleFinger = false
                pagingAxisLocked = false
                verticalDismissCandidate = false
                unzoomedSwipeTranslation = .zero
                parent.lastPanOffset = parent.panOffset
            case .cancelled, .failed:
                if pagingAxisLocked {
                    parent.onPagingEnded(0, 0)
                }
                lastPanTouchCount = 0
                panStartedUnzoomedSingleFinger = false
                pagingAxisLocked = false
                verticalDismissCandidate = false
                unzoomedSwipeTranslation = .zero
                parent.lastPanOffset = parent.panOffset
            default:
                break
            }
        }

        private func clampedPan(_ offset: CGSize, for zoom: CGFloat) -> CGSize {
            let maxX = max(0, (parent.imageRect.width * zoom - parent.containerSize.width) * 0.5)
            let maxY = max(0, (parent.imageRect.height * zoom - parent.containerSize.height) * 0.5)
            return CGSize(
                width: min(max(offset.width, -maxX), maxX),
                height: min(max(offset.height, -maxY), maxY)
            )
        }
    }
}

// MARK: - Floating Draggable & Border-Resizable Live RGB Histogram Overlay

struct FloatingPhotoHistogramOverlay: View {
    let histogram: PhotoRGBHistogram
    let showShadowClipping: Bool
    let showHighlightClipping: Bool
    let onToggleShadowClipping: () -> Void
    let onToggleHighlightClipping: () -> Void

    @AppStorage("veyo.photo.histogramNormX") private var savedNormX: Double = 0.98
    @AppStorage("veyo.photo.histogramNormY") private var savedNormY: Double = 0.04
    @AppStorage("veyo.photo.histogramWidth") private var savedWidth: Double = 152.0
    @AppStorage("veyo.photo.histogramRGBMode") private var showRGBChannels: Bool = true

    @State private var dragStartCenter: CGPoint?
    @State private var activeCenter: CGPoint?
    @State private var resizeStartWidth: CGFloat?
    @State private var resizeStartCenter: CGPoint?
    @State private var activeWidth: CGFloat?
    @State private var isDragging: Bool = false
    @State private var isResizing: Bool = false

    private let aspectRatio: CGFloat = 0.52
    private let minCardWidth: CGFloat = 108
    private let maxCardWidthCap: CGFloat = 260
    private let edgePadding: CGFloat = 10
    private let coordinateSpaceName = "veyoPhotoHistogramCanvas"

    private enum ResizeHandle {
        case leftEdge
        case rightEdge
        case topEdge
        case bottomEdge
        case topLeft
        case topRight
        case bottomLeft
        case bottomRight
    }

    var body: some View {
        GeometryReader { geo in
            let canvas = geo.size
            let cardSize = resolvedCardSize(in: canvas)
            let center = resolvedCenter(for: cardSize, in: canvas)

            ZStack(alignment: .topLeading) {
                histogramCard(size: cardSize, center: center, canvas: canvas)
                    .position(x: center.x, y: center.y)
            }
            .coordinateSpace(name: coordinateSpaceName)
        }
    }

    private func resolvedCardSize(in canvas: CGSize) -> CGSize {
        let maxWidthByCanvas = max(minCardWidth, min(maxCardWidthCap, canvas.width - edgePadding * 2))
        let maxWidthByHeight = max(minCardWidth, (canvas.height - edgePadding * 2) / aspectRatio)
        let upperWidth = min(maxWidthByCanvas, maxWidthByHeight)
        let rawWidth = activeWidth ?? CGFloat(savedWidth)
        let clampedWidth = min(max(rawWidth, minCardWidth), upperWidth)
        return CGSize(width: clampedWidth, height: clampedWidth * aspectRatio)
    }

    private func resolvedCenter(for cardSize: CGSize, in canvas: CGSize) -> CGPoint {
        if let activeCenter {
            return clampCenter(activeCenter, cardSize: cardSize, in: canvas)
        }
        let minX = cardSize.width * 0.5 + edgePadding
        let maxX = max(minX, canvas.width - cardSize.width * 0.5 - edgePadding)
        let minY = cardSize.height * 0.5 + edgePadding
        let maxY = max(minY, canvas.height - cardSize.height * 0.5 - edgePadding)
        let x = minX + CGFloat(min(max(savedNormX, 0), 1)) * (maxX - minX)
        let y = minY + CGFloat(min(max(savedNormY, 0), 1)) * (maxY - minY)
        return CGPoint(x: x, y: y)
    }

    private func clampCenter(_ point: CGPoint, cardSize: CGSize, in canvas: CGSize) -> CGPoint {
        let minX = cardSize.width * 0.5 + edgePadding
        let maxX = max(minX, canvas.width - cardSize.width * 0.5 - edgePadding)
        let minY = cardSize.height * 0.5 + edgePadding
        let maxY = max(minY, canvas.height - cardSize.height * 0.5 - edgePadding)
        return CGPoint(
            x: min(max(point.x, minX), maxX),
            y: min(max(point.y, minY), maxY)
        )
    }

    private func persistNormalizedPosition(_ center: CGPoint, cardSize: CGSize, in canvas: CGSize) {
        let minX = cardSize.width * 0.5 + edgePadding
        let maxX = max(minX, canvas.width - cardSize.width * 0.5 - edgePadding)
        let minY = cardSize.height * 0.5 + edgePadding
        let maxY = max(minY, canvas.height - cardSize.height * 0.5 - edgePadding)
        let spanX = maxX - minX
        let spanY = maxY - minY
        savedNormX = spanX > 0.5 ? Double(min(max((center.x - minX) / spanX, 0), 1)) : 0.5
        savedNormY = spanY > 0.5 ? Double(min(max((center.y - minY) / spanY, 0), 1)) : 0.0
    }

    private func histogramCard(size: CGSize, center: CGPoint, canvas: CGSize) -> some View {
        let borderHighlight = isResizing || isDragging

        return ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VeyoTheme.canvas.opacity(0.68))
                )

            // Live RGB / Luma waveform canvas
            histogramWaveformCanvas
                .padding(.horizontal, 6)
                .padding(.top, 22)
                .padding(.bottom, 6)
                .allowsHitTesting(false)

            // Subtle bottom-left & bottom-right corner resize indicators
            VStack {
                Spacer()
                HStack {
                    CornerResizeBracket(isLeft: true, isActive: isResizing)
                    Spacer()
                    CornerResizeBracket(isLeft: false, isActive: isResizing)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            }
            .allowsHitTesting(false)

            // Card border
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(
                    borderHighlight ? VeyoTheme.accent : VeyoTheme.border.opacity(0.95),
                    lineWidth: borderHighlight ? 1.5 : 1
                )
                .allowsHitTesting(false)

            // Border & bottom-corner resize hit targets
            borderResizeHandles(size: size, center: center, canvas: canvas)

            // Top bar above resize handles: ◀ Shadow Clipping | RGB/LUMA | ▶ Highlight Clipping
            VStack {
                HStack(spacing: 4) {
                    clippingTriangleButton(
                        isShadow: true,
                        isClipped: histogram.hasShadowClipping,
                        isActive: showShadowClipping,
                        action: onToggleShadowClipping
                    )

                    Spacer(minLength: 2)

                    Text(showRGBChannels ? "RGB" : "LUMA")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(VeyoTheme.surface.opacity(0.72), in: Capsule())
                        .allowsHitTesting(false)

                    Spacer(minLength: 2)

                    clippingTriangleButton(
                        isShadow: false,
                        isClipped: histogram.hasHighlightClipping,
                        isActive: showHighlightClipping,
                        action: onToggleHighlightClipping
                    )
                }
                .padding(.horizontal, 3)
                .padding(.top, 2)
                Spacer()
            }
        }
        .frame(width: size.width, height: size.height)
        .shadow(color: Color.black.opacity(0.42), radius: 8, x: 0, y: 3)
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.easeInOut(duration: 0.16)) {
                showRGBChannels.toggle()
            }
        }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(coordinateSpaceName))
                .onChanged { value in
                    guard !isResizing else { return }
                    if dragStartCenter == nil {
                        dragStartCenter = center
                        isDragging = true
                    }
                    guard let start = dragStartCenter else { return }
                    let proposed = CGPoint(
                        x: start.x + value.translation.width,
                        y: start.y + value.translation.height
                    )
                    activeCenter = clampCenter(proposed, cardSize: size, in: canvas)
                }
                .onEnded { _ in
                    if let finalCenter = activeCenter {
                        persistNormalizedPosition(finalCenter, cardSize: size, in: canvas)
                    }
                    dragStartCenter = nil
                    activeCenter = nil
                    isDragging = false
                }
        )
    }

    private var histogramWaveformCanvas: some View {
        Canvas { context, size in
            guard size.width > 4, size.height > 4 else { return }

            // Subtle 25% / 50% / 75% tonal zone guides
            var grid = Path()
            for frac in [0.25, 0.5, 0.75] {
                let x = size.width * frac
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(grid, with: .color(Color.white.opacity(0.09)), lineWidth: 0.6)

            guard !histogram.isEmpty else { return }

            func buildAreaPath(for bins: [Float]) -> (fill: Path, stroke: Path) {
                let count = bins.count
                guard count >= 2 else { return (Path(), Path()) }
                var strokePath = Path()
                let stepX = size.width / CGFloat(count - 1)
                for i in 0..<count {
                    let x = CGFloat(i) * stepX
                    let y = size.height * (1.0 - CGFloat(min(max(bins[i], 0), 1))) * 0.96 + size.height * 0.04
                    let pt = CGPoint(x: x, y: min(size.height, y))
                    if i == 0 {
                        strokePath.move(to: pt)
                    } else {
                        strokePath.addLine(to: pt)
                    }
                }
                var fillPath = strokePath
                fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
                fillPath.addLine(to: CGPoint(x: 0, y: size.height))
                fillPath.closeSubpath()
                return (fillPath, strokePath)
            }

            if showRGBChannels {
                context.drawLayer { layerCtx in
                    layerCtx.blendMode = .plusLighter
                    let rPaths = buildAreaPath(for: histogram.red)
                    let gPaths = buildAreaPath(for: histogram.green)
                    let bPaths = buildAreaPath(for: histogram.blue)

                    layerCtx.fill(rPaths.fill, with: .color(Color(red: 0.95, green: 0.22, blue: 0.22).opacity(0.55)))
                    layerCtx.fill(gPaths.fill, with: .color(Color(red: 0.18, green: 0.82, blue: 0.44).opacity(0.55)))
                    layerCtx.fill(bPaths.fill, with: .color(Color(red: 0.22, green: 0.48, blue: 0.98).opacity(0.58)))

                    layerCtx.stroke(rPaths.stroke, with: .color(Color(red: 1.0, green: 0.36, blue: 0.36).opacity(0.85)), lineWidth: 0.75)
                    layerCtx.stroke(gPaths.stroke, with: .color(Color(red: 0.30, green: 0.92, blue: 0.56).opacity(0.85)), lineWidth: 0.75)
                    layerCtx.stroke(bPaths.stroke, with: .color(Color(red: 0.38, green: 0.64, blue: 1.0).opacity(0.88)), lineWidth: 0.75)
                }
                let lumaPaths = buildAreaPath(for: histogram.luma)
                context.stroke(lumaPaths.stroke, with: .color(Color.white.opacity(0.45)), lineWidth: 0.7)
            } else {
                let lumaPaths = buildAreaPath(for: histogram.luma)
                context.fill(lumaPaths.fill, with: .color(Color.white.opacity(0.32)))
                context.stroke(lumaPaths.stroke, with: .color(Color.white.opacity(0.88)), lineWidth: 1.0)
            }
        }
    }

    private func clippingTriangleButton(
        isShadow: Bool,
        isClipped: Bool,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let tintColor: Color = isShadow
            ? Color(red: 0.118, green: 0.655, blue: 1.0) // #1EA7FF sky blue
            : Color(red: 1.0, green: 0.353, blue: 0.322) // #FF5A52 coral red
        let iconColor: Color = (isActive || isClipped)
            ? tintColor
            : VeyoTheme.textMuted.opacity(0.68)
        let borderColor: Color = isActive
            ? tintColor
            : (isClipped ? tintColor.opacity(0.55) : VeyoTheme.border.opacity(0.75))
        let fillColor: Color = isActive
            ? tintColor.opacity(0.22)
            : VeyoTheme.surface.opacity(0.62)

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(fillColor)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(borderColor, lineWidth: isActive ? 1.25 : 0.8)
                    )
                    .frame(width: 19, height: 16)

                Image(systemName: isShadow ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(iconColor)
            }
            .frame(width: 26, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isShadow ? (isActive ? "关闭欠曝警告" : "显示欠曝警告") : (isActive ? "关闭过曝警告" : "显示过曝警告"))
    }

    @ViewBuilder
    private func borderResizeHandles(size: CGSize, center: CGPoint, canvas: CGSize) -> some View {
        let edgeThickness: CGFloat = 12
        let cornerSize: CGFloat = 24
        let topExclusion: CGFloat = 28
        let topInnerW = max(10, size.width - topExclusion * 2)
        let bottomInnerW = max(10, size.width - cornerSize * 2)
        let sideInnerH = max(10, size.height - topExclusion - cornerSize)
        let sideCenterY = topExclusion + sideInnerH * 0.5

        ZStack {
            // Left & Right edge resize strips (excluding top clipping triangle buttons)
            Color.clear
                .frame(width: edgeThickness, height: sideInnerH)
                .contentShape(Rectangle())
                .position(x: edgeThickness * 0.5, y: sideCenterY)
                .highPriorityGesture(resizeGesture(for: .leftEdge, size: size, center: center, canvas: canvas))

            Color.clear
                .frame(width: edgeThickness, height: sideInnerH)
                .contentShape(Rectangle())
                .position(x: size.width - edgeThickness * 0.5, y: sideCenterY)
                .highPriorityGesture(resizeGesture(for: .rightEdge, size: size, center: center, canvas: canvas))

            // Top & Bottom edge resize strips
            Color.clear
                .frame(width: topInnerW, height: edgeThickness)
                .contentShape(Rectangle())
                .position(x: size.width * 0.5, y: edgeThickness * 0.5)
                .highPriorityGesture(resizeGesture(for: .topEdge, size: size, center: center, canvas: canvas))

            Color.clear
                .frame(width: bottomInnerW, height: edgeThickness)
                .contentShape(Rectangle())
                .position(x: size.width * 0.5, y: size.height - edgeThickness * 0.5)
                .highPriorityGesture(resizeGesture(for: .bottomEdge, size: size, center: center, canvas: canvas))

            // Bottom corner resize zones (top corners reserved for clipping warning toggles)
            Color.clear
                .frame(width: cornerSize, height: cornerSize)
                .contentShape(Rectangle())
                .position(x: cornerSize * 0.5, y: size.height - cornerSize * 0.5)
                .highPriorityGesture(resizeGesture(for: .bottomLeft, size: size, center: center, canvas: canvas))

            Color.clear
                .frame(width: cornerSize, height: cornerSize)
                .contentShape(Rectangle())
                .position(x: size.width - cornerSize * 0.5, y: size.height - cornerSize * 0.5)
                .highPriorityGesture(resizeGesture(for: .bottomRight, size: size, center: center, canvas: canvas))
        }
        .frame(width: size.width, height: size.height)
    }

    private func resizeGesture(
        for handle: ResizeHandle,
        size: CGSize,
        center: CGPoint,
        canvas: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(coordinateSpaceName))
            .onChanged { value in
                if resizeStartWidth == nil {
                    resizeStartWidth = size.width
                    resizeStartCenter = center
                    isResizing = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                guard let startW = resizeStartWidth, let startC = resizeStartCenter else { return }
                let dx = value.translation.width
                let dy = value.translation.height

                let widthDelta: CGFloat
                switch handle {
                case .leftEdge:
                    widthDelta = -dx
                case .rightEdge:
                    widthDelta = dx
                case .topEdge:
                    widthDelta = -dy / aspectRatio
                case .bottomEdge:
                    widthDelta = dy / aspectRatio
                case .topLeft:
                    widthDelta = (-dx + (-dy / aspectRatio)) * 0.5
                case .topRight:
                    widthDelta = (dx + (-dy / aspectRatio)) * 0.5
                case .bottomLeft:
                    widthDelta = (-dx + (dy / aspectRatio)) * 0.5
                case .bottomRight:
                    widthDelta = (dx + (dy / aspectRatio)) * 0.5
                }

                let maxWidthByCanvas = max(minCardWidth, min(maxCardWidthCap, canvas.width - edgePadding * 2))
                let maxWidthByHeight = max(minCardWidth, (canvas.height - edgePadding * 2) / aspectRatio)
                let upperWidth = min(maxWidthByCanvas, maxWidthByHeight)
                let newWidth = min(max(startW + widthDelta, minCardWidth), upperWidth)
                let actualDW = newWidth - startW
                let actualDH = actualDW * aspectRatio

                // Anchor the opposite edge/corner so border resizing feels physically grounded
                var nextCenter = startC
                switch handle {
                case .leftEdge:
                    nextCenter.x = startC.x - actualDW * 0.5
                case .rightEdge:
                    nextCenter.x = startC.x + actualDW * 0.5
                case .topEdge:
                    nextCenter.y = startC.y - actualDH * 0.5
                case .bottomEdge:
                    nextCenter.y = startC.y + actualDH * 0.5
                case .topLeft:
                    nextCenter.x = startC.x - actualDW * 0.5
                    nextCenter.y = startC.y - actualDH * 0.5
                case .topRight:
                    nextCenter.x = startC.x + actualDW * 0.5
                    nextCenter.y = startC.y - actualDH * 0.5
                case .bottomLeft:
                    nextCenter.x = startC.x - actualDW * 0.5
                    nextCenter.y = startC.y + actualDH * 0.5
                case .bottomRight:
                    nextCenter.x = startC.x + actualDW * 0.5
                    nextCenter.y = startC.y + actualDH * 0.5
                }

                let newSize = CGSize(width: newWidth, height: newWidth * aspectRatio)
                activeWidth = newWidth
                activeCenter = clampCenter(nextCenter, cardSize: newSize, in: canvas)
            }
            .onEnded { _ in
                if let finalW = activeWidth {
                    savedWidth = Double(finalW)
                    let finalSize = CGSize(width: finalW, height: finalW * aspectRatio)
                    if let finalCenter = activeCenter {
                        persistNormalizedPosition(finalCenter, cardSize: finalSize, in: canvas)
                    }
                }
                resizeStartWidth = nil
                resizeStartCenter = nil
                activeWidth = nil
                activeCenter = nil
                isResizing = false
            }
    }
}

private struct CornerResizeBracket: View {
    let isLeft: Bool
    let isActive: Bool

    var body: some View {
        Path { path in
            if isLeft {
                path.move(to: CGPoint(x: 1, y: 1))
                path.addLine(to: CGPoint(x: 1, y: 6))
                path.addLine(to: CGPoint(x: 6, y: 6))
            } else {
                path.move(to: CGPoint(x: 6, y: 1))
                path.addLine(to: CGPoint(x: 6, y: 6))
                path.addLine(to: CGPoint(x: 1, y: 6))
            }
        }
        .stroke(
            isActive ? VeyoTheme.accent : VeyoTheme.textSecondary.opacity(0.55),
            style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
        )
        .frame(width: 7, height: 7)
    }
}
