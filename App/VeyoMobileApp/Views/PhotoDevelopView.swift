import SwiftUI
import VeyoMobileCore
import VeyoPhotoEngine

struct PhotoDevelopView: View {
    @Bindable var viewModel: DarkroomViewModel
    let offlineOverlay: AnyView

    private enum PhotoDeckMode: String, CaseIterable, Identifiable {
        case grade
        case crop
        case mask
        case rating

        var id: String { rawValue }

        var title: String {
            switch self {
            case .grade: return "调色"
            case .crop: return "裁切"
            case .mask: return "遮罩"
            case .rating: return "评分"
            }
        }

        var icon: String {
            switch self {
            case .grade: return "slider.horizontal.3"
            case .crop: return "crop.rotate"
            case .mask: return "wand.and.stars"
            case .rating: return "star.fill"
            }
        }
    }

    @State private var activeDeckMode: PhotoDeckMode = .grade
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.22)

    var body: some View {
        VStack(spacing: 8) {
            photoHeader
                .padding(.horizontal, 14)

            photoCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 12)

            photoControlsDeck
                .padding(.horizontal, 12)
                .padding(.bottom, 6)
        }
        .onChange(of: viewModel.selectedClipID) { _, _ in
            zoomScale = 1.0
            lastZoomScale = 1.0
            panOffset = .zero
            lastPanOffset = .zero
        }
        .onChange(of: viewModel.isCroppingPhoto) { _, isCropping in
            if !isCropping && activeDeckMode == .crop {
                activeDeckMode = .grade
            }
        }
        .onChange(of: viewModel.isEditingPhotoMasks) { _, isMasking in
            if !isMasking && activeDeckMode == .mask {
                activeDeckMode = .grade
            }
        }
    }

    // MARK: - Header

    private var photoHeader: some View {
        HStack(spacing: 8) {
            Button {
                viewModel.switchTab(to: .mediaBin)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)

            Text(viewModel.selectedMediaItem?.filename ?? "照片")
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()

            if let posText = viewModel.currentMediaPositionText {
                Text(posText)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            if viewModel.activePhotoProxy?.decodeMode == .embeddedPreviewFallback {
                Text("預覽模式")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.yellow.opacity(0.92), in: Capsule())
            }

            if let dimsText = croppedDimensionsBadge {
                Text(dimsText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
            } else if let spec = viewModel.activePhotoSpecText {
                Text(spec)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.08), in: Capsule())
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

    // MARK: - Canvas (Zoom/Pan/Before-After + Interactive Rule-of-Thirds Crop)

    private var photoCanvas: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)

            if let previewImage = viewModel.activePhotoPreviewImage {
                GeometryReader { proxy in
                    let imageRect = aspectFitRect(
                        imageSize: previewImage.size,
                        in: proxy.size,
                        padding: viewModel.isCroppingPhoto ? 18 : 6
                    )

                    ZStack {
                        Image(uiImage: previewImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: imageRect.width, height: imageRect.height)
                            .position(x: imageRect.midX, y: imageRect.midY)
                            .scaleEffect(viewModel.isCroppingPhoto ? 1.0 : zoomScale)
                            .offset(viewModel.isCroppingPhoto ? .zero : panOffset)

                        if viewModel.isCroppingPhoto, let dims = viewModel.rotatedPhotoDimensions() {
                            RuleOfThirdsCropOverlay(
                                crop: Binding(
                                    get: { viewModel.photoGrade.crop },
                                    set: { viewModel.photoGrade.crop = $0 }
                                ),
                                imageRect: imageRect,
                                aspectRatio: viewModel.photoGrade.cropAspect,
                                sourceAspect: dims.height > 0 ? Double(dims.width) / Double(dims.height) : 1.5,
                                accent: accent,
                                onCommit: { committed in
                                    viewModel.updatePhotoCrop(committed)
                                }
                            )
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .gesture(viewModel.isCroppingPhoto ? nil : zoomAndPanGestures(containerSize: proxy.size))
                    .onTapGesture(count: 2) {
                        guard !viewModel.isCroppingPhoto else { return }
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            zoomScale = 1.0
                            lastZoomScale = 1.0
                            panOffset = .zero
                            lastPanOffset = .zero
                        }
                    }
                    .onLongPressGesture(
                        minimumDuration: 0.16,
                        maximumDistance: 24,
                        pressing: { pressing in
                            guard !viewModel.isCroppingPhoto else { return }
                            viewModel.setBeforeAfterHeld(pressing)
                        },
                        perform: {}
                    )
                }

                if viewModel.activeClipAvailability == .available && !viewModel.isCroppingPhoto {
                    VStack {
                        HStack {
                            if viewModel.isBeforeAfterHeld {
                                Text("原片 Before")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.92), in: Capsule())
                            } else if zoomScale > 1.05 {
                                Text(String(format: "%.1f×", zoomScale))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.65), in: Capsule())
                            }
                            Spacer()
                        }
                        Spacer()
                        HStack {
                            Text("长按对比 · 双指缩放 · 左右滑切换")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.black.opacity(0.45), in: Capsule())
                                .allowsHitTesting(false)

                            Spacer()

                            Button {
                                viewModel.enterFullscreenPreview()
                            } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                                    .background(.black.opacity(0.58), in: Circle())
                                    .overlay(Circle().stroke(.white.opacity(0.18), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("全屏预览")
                        }
                    }
                    .padding(10)
                }
            } else if viewModel.isImporting {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("正在解码高像素照片...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            } else {
                Text("暂无可显示照片")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }

            if viewModel.activeClipAvailability == .missing {
                offlineOverlay
            }

            if viewModel.isGeneratingMask {
                VStack {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                        Text("生成遮罩中…")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.72), in: Capsule())
                    .padding(.top, 12)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(viewModel.activeClipAvailability == .missing ? Color.red.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func zoomAndPanGestures(containerSize: CGSize) -> some Gesture {
        let magnify = MagnifyGesture()
            .onChanged { value in
                let next = min(max(lastZoomScale * value.magnification, 1.0), 5.0)
                zoomScale = next
                if next <= 1.01 {
                    panOffset = .zero
                }
            }
            .onEnded { _ in
                lastZoomScale = zoomScale
                if zoomScale <= 1.02 {
                    zoomScale = 1.0
                    lastZoomScale = 1.0
                    panOffset = .zero
                    lastPanOffset = .zero
                }
            }

        let drag = DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard zoomScale > 1.02 else { return }
                let maxX = containerSize.width * (zoomScale - 1.0) * 0.5
                let maxY = containerSize.height * (zoomScale - 1.0) * 0.5
                let tx = min(max(lastPanOffset.width + value.translation.width, -maxX), maxX)
                let ty = min(max(lastPanOffset.height + value.translation.height, -maxY), maxY)
                panOffset = CGSize(width: tx, height: ty)
            }
            .onEnded { value in
                if zoomScale > 1.02 {
                    lastPanOffset = panOffset
                } else if zoomScale <= 1.01 && !viewModel.isCroppingPhoto {
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > 60 && abs(dx) > abs(dy) * 1.5 {
                        viewModel.navigateRelative(offset: dx < 0 ? 1 : -1)
                    }
                }
            }

        return SimultaneousGesture(magnify, drag)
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
            DevelopDrawerGrabber(
                isExpanded: viewModel.isDevelopDrawerExpanded,
                collapsedTitle: "调色 / 裁切 / 遮罩 / 评分",
                onSetExpanded: { expanded in
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        viewModel.setDevelopDrawerExpanded(expanded)
                    }
                }
            )

            if viewModel.isDevelopDrawerExpanded {
                HStack(spacing: 5) {
                    ForEach(PhotoDeckMode.allCases) { mode in
                        let selected = activeDeckMode == mode
                        Button {
                            selectPhotoDeckMode(mode)
                        } label: {
                            Label(mode.title, systemImage: mode.icon)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? .black : .white.opacity(0.8))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? accent : Color.white.opacity(0.08),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(mode != .rating && !isEditingAvailable)
                    }

                    Spacer(minLength: 4)

                    if activeDeckMode == .crop {
                        Button {
                            viewModel.rotatePhoto90Degrees()
                        } label: {
                            Label("旋转 90°", systemImage: "rotate.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(Color.white.opacity(0.1), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!isEditingAvailable)

                        Button("重置") {
                            viewModel.resetPhotoCrop()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(viewModel.photoGrade.hasCropOrRotation ? accent : .white.opacity(0.35))
                        .disabled(!isEditingAvailable || !viewModel.photoGrade.hasCropOrRotation)
                    } else if activeDeckMode == .grade {
                        Button("重置调色") {
                            viewModel.resetPhotoBasicParameters()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(viewModel.photoGrade.hasBasicAdjustments ? .red.opacity(0.9) : .white.opacity(0.35))
                        .disabled(!isEditingAvailable || !viewModel.photoGrade.hasBasicAdjustments)
                    } else if activeDeckMode == .mask && viewModel.isGeneratingMask {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                }

                switch activeDeckMode {
                case .grade:
                    basicGradingToolbar
                        .disabled(!isEditingAvailable)
                        .opacity(isEditingAvailable ? 1.0 : 0.45)
                case .crop:
                    cropToolbar
                        .disabled(!isEditingAvailable)
                        .opacity(isEditingAvailable ? 1.0 : 0.45)
                case .mask:
                    maskToolbar
                        .disabled(!isEditingAvailable)
                        .opacity(isEditingAvailable ? 1.0 : 0.45)
                case .rating:
                    DevelopRatingPanelView(
                        rating: viewModel.activeItemRating,
                        isEnabled: viewModel.selectedClipID != nil,
                        onSetRating: { viewModel.setActiveItemRating($0) }
                    )
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .padding(.bottom, viewModel.isDevelopDrawerExpanded ? 12 : 4)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private func selectPhotoDeckMode(_ mode: PhotoDeckMode) {
        activeDeckMode = mode
        if mode == .crop {
            withAnimation(.easeInOut(duration: 0.15)) {
                zoomScale = 1.0
                lastZoomScale = 1.0
                panOffset = .zero
                lastPanOffset = .zero
            }
            viewModel.togglePhotoCropMode(true)
        } else {
            viewModel.togglePhotoCropMode(false)
        }
        viewModel.setPhotoMaskEditing(mode == .mask)
    }

    private var basicGradingToolbar: some View {
        let param = viewModel.selectedPhotoParameter
        let currentValue = viewModel.photoGrade.value(for: param)

        return VStack(spacing: 10) {
            HStack {
                Label(param.title, systemImage: param.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                Spacer()

                Text(param.formattedValue(currentValue))
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundStyle(accent)

                Button {
                    viewModel.resetSelectedPhotoParameter()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(abs(currentValue) > 0.001 ? .white : .white.opacity(0.3))
                        .padding(6)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .disabled(abs(currentValue) <= 0.001)
                .accessibilityLabel("重置当前参数")
            }

            Slider(
                value: Binding(
                    get: { viewModel.photoGrade.value(for: viewModel.selectedPhotoParameter) },
                    set: { viewModel.updateSelectedPhotoParameterValue($0) }
                ),
                in: param.range,
                step: param.step,
                onEditingChanged: { editing in
                    if !editing {
                        viewModel.commitPhotoParameterEdit()
                    }
                }
            )
            .tint(accent)

            photoParameterStrip { item in
                abs(viewModel.photoGrade.value(for: item)) > 0.001
            }
        }
    }

    private func photoParameterStrip(isModified: @escaping (PhotoGradeParameter) -> Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(PhotoGradeParameter.allCases) { item in
                    let isSelected = item == viewModel.selectedPhotoParameter
                    let modified = isModified(item)
                    Button {
                        viewModel.selectedPhotoParameter = item
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: item.systemImage)
                                .font(.system(size: 16, weight: .medium))
                            Text(item.title)
                                .font(.caption2.weight(isSelected ? .semibold : .regular))
                            Circle()
                                .fill(modified ? accent : Color.clear)
                                .frame(width: 4, height: 4)
                        }
                        .frame(width: 56, height: 54)
                        .foregroundStyle(isSelected ? .black : .white.opacity(0.82))
                        .background(
                            isSelected ? Color.white : Color.white.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var maskToolbar: some View {
        let param = viewModel.selectedPhotoParameter

        return VStack(spacing: 10) {
            // Row A: existing mask capsules + Add Mask menu
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.photoGrade.masks) { layer in
                            let selected = layer.id == viewModel.selectedMaskID
                            Button {
                                viewModel.selectPhotoMask(id: layer.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: layer.kind.systemImage)
                                        .font(.system(size: 11, weight: .semibold))
                                    Text(layer.name)
                                        .font(.caption2.weight(.semibold))
                                    if layer.isInverted {
                                        Text("反")
                                            .font(.system(size: 9, weight: .bold))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(selected ? Color.black.opacity(0.18) : Color.white.opacity(0.16), in: Capsule())
                                    }
                                }
                                .foregroundStyle(selected ? .black : .white.opacity(0.88))
                                .opacity(layer.isEnabled ? 1.0 : 0.45)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? Color.white : Color.white.opacity(0.09),
                                    in: Capsule()
                                )
                            }
                            .buttonStyle(.plain)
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
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(accent, in: Capsule())
                }
                .disabled(viewModel.isGeneratingMask)
            }

            if viewModel.photoGrade.masks.isEmpty {
                Text("点击「+ 添加遮罩」，AI 自动识别主体 / 人物 / 背景 / 天空")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 18)
            } else if let layer = viewModel.selectedMaskLayer {
                let currentValue = layer.adjustments.value(for: param)

                // Row B: Mask quick actions
                HStack(spacing: 6) {
                    Button {
                        viewModel.toggleMaskOverlayPinned()
                    } label: {
                        Label("遮罩预览", systemImage: viewModel.isMaskOverlayVisible ? "eye.fill" : "eye.slash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(viewModel.isMaskOverlayVisible ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(viewModel.isMaskOverlayVisible ? Color.red.opacity(0.85) : Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.toggleSelectedMaskInverted()
                    } label: {
                        Label("反选", systemImage: "circle.lefthalf.filled")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(layer.isInverted ? .black : .white.opacity(0.85))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(layer.isInverted ? accent : Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        viewModel.toggleSelectedMaskEnabled()
                    } label: {
                        Label(layer.isEnabled ? "启用" : "已停用", systemImage: "power")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(layer.isEnabled ? .white : .white.opacity(0.5))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(layer.isEnabled ? Color.white.opacity(0.14) : Color.white.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)

                    Button {
                        viewModel.deleteSelectedMask()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.red.opacity(0.92))
                            .padding(6)
                            .background(Color.red.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("删除遮罩")
                }

                // Row C: Local adjustment slider + parameter icons
                HStack {
                    Label(param.title, systemImage: param.systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)

                    Spacer()

                    Text(param.formattedValue(currentValue))
                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                        .foregroundStyle(accent)

                    Button {
                        viewModel.resetSelectedMaskParameter()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(abs(currentValue) > 0.001 ? .white : .white.opacity(0.3))
                            .padding(6)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .disabled(abs(currentValue) <= 0.001)
                    .accessibilityLabel("重置当前遮罩参数")
                }

                Slider(
                    value: Binding(
                        get: { viewModel.selectedMaskLayer?.adjustments.value(for: viewModel.selectedPhotoParameter) ?? 0 },
                        set: { viewModel.updateSelectedMaskParameterValue($0) }
                    ),
                    in: param.range,
                    step: param.step,
                    onEditingChanged: { editing in
                        if editing {
                            viewModel.beginMaskAdjustmentDrag()
                        } else {
                            viewModel.commitPhotoParameterEdit()
                        }
                    }
                )
                .tint(accent)

                photoParameterStrip { item in
                    abs(layer.adjustments.value(for: item)) > 0.001
                }
            }
        }
    }

    private var cropToolbar: some View {
        VStack(spacing: 10) {
            HStack {
                if let dims = viewModel.rotatedPhotoDimensions() {
                    let out = viewModel.photoGrade.crop.croppedDimensions(sourceWidth: dims.width, sourceHeight: dims.height)
                    Text("输出尺寸：\(out.width) × \(out.height)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                }
                Spacer()
                Button {
                    activeDeckMode = .grade
                    viewModel.togglePhotoCropMode(false)
                } label: {
                    Text("完成裁切")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(accent, in: Capsule())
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
                                .font(.caption.weight(selected ? .bold : .medium))
                                .foregroundStyle(selected ? .black : .white.opacity(0.82))
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(
                                    selected ? Color.white : Color.white.opacity(0.08),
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
                context.stroke(border, with: .color(.white.opacity(0.92)), lineWidth: 1.5)

                var grid = Path()
                for step in [1.0 / 3.0, 2.0 / 3.0] {
                    let gx = rect.minX + rect.width * step
                    grid.move(to: CGPoint(x: gx, y: rect.minY))
                    grid.addLine(to: CGPoint(x: gx, y: rect.maxY))

                    let gy = rect.minY + rect.height * step
                    grid.move(to: CGPoint(x: rect.minX, y: gy))
                    grid.addLine(to: CGPoint(x: rect.maxX, y: gy))
                }
                context.stroke(grid, with: .color(.white.opacity(0.38)), lineWidth: 0.8)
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
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.white, lineWidth: 1.5))
            } else {
                Capsule()
                    .fill(Color.white.opacity(0.9))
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
