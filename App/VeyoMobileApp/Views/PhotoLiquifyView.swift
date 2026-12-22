import CoreImage
import Metal
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

private enum LiquifyStudioTab: String, CaseIterable, Identifiable {
    case autoFace
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .autoFace: return "自动美型"
        case .manual: return "手动液化"
        }
    }
}

private enum AutoFaceParam: String, CaseIterable, Identifiable {
    case slimFace
    case jawline
    case eyeEnlarge
    case slimNose
    case smallFace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slimFace: return "瘦脸"
        case .jawline: return "收下颌"
        case .eyeEnlarge: return "大眼"
        case .slimNose: return "瘦鼻"
        case .smallFace: return "小脸"
        }
    }

    var iconName: String {
        switch self {
        case .slimFace: return "face.smiling"
        case .jawline: return "chevron.down.circle"
        case .eyeEnlarge: return "eye"
        case .slimNose: return "triangle"
        case .smallFace: return "circle.dashed"
        }
    }
}

private struct SendableCGImageForLiquify: @unchecked Sendable {
    let image: CGImage
}

/// Full-screen interactive GPU Liquify Studio:
/// - Phase 1: Manual GPU Liquify Brush (Push / Pinch / Bloat / Restore)
/// - Phase 2: On-device Vision AI Auto Face Liquify (瘦脸 / 收下颌 / 大眼 / 瘦鼻 / 小脸) with multi-person group selection & focus zoom
struct PhotoLiquifyView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DarkroomViewModel

    @State private var activeTab: LiquifyStudioTab = .autoFace

    @State private var baseImage: UIImage?
    @State private var baseCIImage: CIImage?
    @State private var displayImage: UIImage?

    @State private var draftSettings: PhotoLiquifySettings = .default
    @State private var redoStack: [PhotoLiquifyStroke] = []

    // Auto Face state
    @State private var isDetectingFaces = false
    @State private var detectedFaceAvatars: [UUID: Data] = [:]
    @State private var selectedFaceID: UUID? // nil = All faces together (全员)
    @State private var selectedAutoParam: AutoFaceParam = .slimFace
    @State private var isScrubbingAutoSlider = false
    @State private var showFaceBoxes = true

    // Manual Brush state
    @State private var selectedTool: PhotoLiquifyToolKind = .push
    @State private var brushRadius: Double = 0.09
    @State private var brushStrength: Double = 0.55
    @State private var activeStroke: PhotoLiquifyStroke?
    @State private var cursorScreenPoint: CGPoint?
    @State private var isAdjustingBrushSize = false
    @State private var isComparingOriginal = false

    // Zoom & pan state (1x...6x) for precision face/detail work
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var isPanningMode = false

    private let processor = PhotoLiquifyProcessor(gridSize: 224)
    private let ciContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }
        return CIContext(options: [.cacheIntermediates: false])
    }()
    private let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private var canUndoManual: Bool { !draftSettings.strokes.isEmpty }
    private var canRedoManual: Bool { !redoStack.isEmpty }
    private var hasAnyEdits: Bool { !draftSettings.isDefault }

    private var manualToolHint: String {
        switch selectedTool {
        case .push: return "推拉：按住脸颊、下颌或腰线边缘，向内轻轻滑动"
        case .pinch: return "收缩：在想变瘦的部位轻点或小范围涂抹"
        case .bloat: return "膨胀：在想更饱满（颅顶/眼睛）的部位轻点"
        case .restore: return "还原：涂抹变形过度的区域，局部擦回原样"
        }
    }

    var body: some View {
        ZStack {
            VeyoTheme.canvas.ignoresSafeArea()

            VStack(spacing: 0) {
                topHeaderBar
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 8)

                canvasStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomControlDeck
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            draftSettings = viewModel.photoGrade.liquify
            if let base = viewModel.renderBasePhotoForLiquify() {
                baseImage = base
                if let cg = base.cgImage {
                    baseCIImage = CIImage(cgImage: cg)
                    runFaceDetection(on: cg)
                }
                renderPreviewImage()
            }
        }
    }

    // MARK: - Top Navigation Bar

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            Button("取消") {
                dismiss()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(VeyoTheme.textSecondary)
            .buttonStyle(.plain)

            Spacer()

            // Dual-mode switcher: 自动美型 | 手动液化
            HStack(spacing: 2) {
                ForEach(LiquifyStudioTab.allCases) { tab in
                    let active = activeTab == tab
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeTab = tab
                            if tab == .autoFace {
                                isPanningMode = false
                            }
                        }
                    } label: {
                        Text(tab.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(active ? VeyoTheme.accent : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(VeyoTheme.surface, in: Capsule())
            .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))

            Spacer()

            HStack(spacing: 6) {
                if activeTab == .manual {
                    Button {
                        performUndo()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(canUndoManual ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canUndoManual)

                    Button {
                        performRedo()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(canRedoManual ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canRedoManual)
                }

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.applyPhotoLiquify(draftSettings)
                    dismiss()
                } label: {
                    Text("完成")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(VeyoTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Interactive GPU Liquify Canvas

    private var canvasStage: some View {
        GeometryReader { proxy in
            let stageSize = proxy.size
            let shownImage = isComparingOriginal ? baseImage : (displayImage ?? baseImage)
            let imgSize = shownImage?.size ?? CGSize(width: 1, height: 1)
            let fitRect = aspectFitRect(imageSize: imgSize, in: stageSize)
            let brushDiameterPx = CGFloat(brushRadius * 2.0) * min(fitRect.width, fitRect.height) * zoomScale

            ZStack {
                Color.black

                if let shownImage {
                    ZStack {
                        Image(uiImage: shownImage)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: stageSize.width, height: stageSize.height)

                        // Interactive Face Selection Overlays in Auto Face mode
                        if activeTab == .autoFace,
                           showFaceBoxes,
                           !isScrubbingAutoSlider,
                           !isComparingOriginal,
                           !draftSettings.faceAdjustments.isEmpty {
                            ForEach(Array(draftSettings.faceAdjustments.enumerated()), id: \.element.id) { idx, face in
                                let isSelected = selectedFaceID == nil || selectedFaceID == face.id
                                let isPrimarySelected = selectedFaceID == face.id
                                let rect = CGRect(
                                    x: fitRect.minX + CGFloat(face.boxX) * fitRect.width,
                                    y: fitRect.minY + CGFloat(face.boxY) * fitRect.height,
                                    width: max(18, CGFloat(face.boxWidth) * fitRect.width),
                                    height: max(18, CGFloat(face.boxHeight) * fitRect.height)
                                )

                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedFaceID = (selectedFaceID == face.id) ? nil : face.id
                                } label: {
                                    ZStack(alignment: .topLeading) {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(
                                                isPrimarySelected ? VeyoTheme.accent : Color.white.opacity(isSelected ? 0.72 : 0.25),
                                                lineWidth: isPrimarySelected ? (2.0 / zoomScale) : (1.1 / zoomScale)
                                            )
                                            .frame(width: rect.width, height: rect.height)

                                        if draftSettings.faceAdjustments.count > 1 || !face.isDefault {
                                            Text("#\(idx + 1)")
                                                .font(.system(size: max(7, 9 / zoomScale), weight: .bold, design: .monospaced))
                                                .foregroundStyle(isPrimarySelected ? VeyoTheme.onAccent : .white)
                                                .padding(.horizontal, 4 / zoomScale)
                                                .padding(.vertical, 1 / zoomScale)
                                                .background(
                                                    isPrimarySelected ? VeyoTheme.accent : Color.black.opacity(0.65),
                                                    in: Capsule()
                                                )
                                                .offset(y: -14 / zoomScale)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                .position(x: rect.midX, y: rect.midY)
                            }
                        }
                    }
                    .scaleEffect(zoomScale)
                    .offset(panOffset)
                    .clipped()
                } else {
                    ProgressView().tint(VeyoTheme.accent)
                }

                // Live brush ring under finger while painting in manual mode
                if activeTab == .manual, let pt = cursorScreenPoint, !isPanningMode, !isComparingOriginal {
                    brushCursorOverlay(diameter: brushDiameterPx)
                        .position(pt)
                        .allowsHitTesting(false)
                }

                // Center preview ring while scrubbing Brush Size slider
                if activeTab == .manual, isAdjustingBrushSize {
                    brushCursorOverlay(diameter: brushDiameterPx)
                        .position(x: stageSize.width * 0.5, y: stageSize.height * 0.5)
                        .allowsHitTesting(false)
                }

                // Original comparison badge or detecting spinner
                VStack {
                    if isComparingOriginal {
                        Text("原图对比中")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                            .padding(.top, 12)
                    } else if isDetectingFaces && activeTab == .autoFace {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.65).tint(.white)
                            Text("正在识别面部关键点…")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(.top, 12)
                    }
                    Spacer()
                }
                .allowsHitTesting(false)

                // Bottom floating canvas utilities
                VStack {
                    Spacer()
                    HStack(spacing: 7) {
                        // Focus on selected face (huge win for group photos!)
                        if activeTab == .autoFace, let selID = selectedFaceID,
                           let face = draftSettings.faceAdjustments.first(where: { $0.id == selID }) {
                            Button {
                                focusOnFace(face, stageSize: stageSize, fitRect: fitRect)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "scope")
                                    Text("放大看此人")
                                }
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(VeyoTheme.onAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(VeyoTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else if activeTab == .manual {
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    if zoomScale > 1.02 {
                                        isPanningMode.toggle()
                                    } else {
                                        zoomScale = 2.2
                                        lastZoomScale = 2.2
                                        isPanningMode = true
                                    }
                                }
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isPanningMode ? "hand.raised.fill" : "magnifyingglass")
                                    Text(isPanningMode ? "移动中" : String(format: "%.1f×", zoomScale))
                                        .monospacedDigit()
                                }
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(isPanningMode ? VeyoTheme.onAccent : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isPanningMode ? VeyoTheme.accent : Color.black.opacity(0.68), in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.7))
                            }
                            .buttonStyle(.plain)
                        }

                        if zoomScale > 1.02 || panOffset != .zero {
                            Button {
                                resetViewport()
                            } label: {
                                Text("复位视图")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.68), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        if activeTab == .autoFace && !draftSettings.faceAdjustments.isEmpty {
                            Button {
                                showFaceBoxes.toggle()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Image(systemName: showFaceBoxes ? "viewfinder" : "viewfinder.circle")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(showFaceBoxes ? VeyoTheme.accent : .white.opacity(0.7))
                                    .frame(width: 28, height: 28)
                                    .background(Color.black.opacity(0.68), in: Circle())
                            }
                            .buttonStyle(.plain)
                        }

                        Spacer()

                        if hasAnyEdits {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                redoStack.removeAll()
                                draftSettings.reset()
                                renderPreviewImage()
                            } label: {
                                Text("全部重置")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.68), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        // Press-and-hold Compare Original pill
                        HStack(spacing: 4) {
                            Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                            Text("对比")
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isComparingOriginal ? VeyoTheme.onAccent : .white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(isComparingOriginal ? VeyoTheme.accent : Color.black.opacity(0.68), in: Capsule())
                        .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.7))
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in
                                    if !isComparingOriginal {
                                        isComparingOriginal = true
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    }
                                }
                                .onEnded { _ in
                                    isComparingOriginal = false
                                }
                        )
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: activeTab == .autoFace ? 6 : 0)
                    .onChanged { value in
                        // In Auto Face mode, dragging directly pans when zoomed in!
                        if activeTab == .autoFace || isPanningMode {
                            if zoomScale > 1.02 {
                                panOffset = CGSize(
                                    width: lastPanOffset.width + value.translation.width,
                                    height: lastPanOffset.height + value.translation.height
                                )
                            }
                            return
                        }
                        cursorScreenPoint = value.location
                        guard let normPt = normalizedImagePoint(
                            from: value.location,
                            stageSize: stageSize,
                            fitRect: fitRect
                        ) else { return }

                        if activeStroke == nil {
                            activeStroke = PhotoLiquifyStroke(
                                tool: selectedTool,
                                points: [normPt],
                                radius: brushRadius,
                                strength: brushStrength
                            )
                        } else {
                            if let last = activeStroke?.points.last {
                                let dist = hypot(normPt.x - last.x, normPt.y - last.y)
                                if dist < 0.004 && selectedTool == .push {
                                    return
                                }
                            }
                            activeStroke?.points.append(normPt)
                        }
                        renderPreviewImage()
                    }
                    .onEnded { _ in
                        if activeTab == .autoFace || isPanningMode {
                            lastPanOffset = panOffset
                            return
                        }
                        cursorScreenPoint = nil
                        if let finished = activeStroke, !finished.points.isEmpty {
                            draftSettings.isEnabled = true
                            draftSettings.strokes.append(finished)
                            redoStack.removeAll()
                            activeStroke = nil
                            renderPreviewImage()
                        } else {
                            activeStroke = nil
                        }
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { scale in
                        let next = min(max(lastZoomScale * scale, 1.0), 6.0)
                        zoomScale = next
                        if next <= 1.02 {
                            panOffset = .zero
                            lastPanOffset = .zero
                            isPanningMode = false
                        }
                    }
                    .onEnded { _ in
                        lastZoomScale = zoomScale
                    }
            )
        }
    }

    private func brushCursorOverlay(diameter: CGFloat) -> some View {
        let clamped = max(18, min(diameter, 320))
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.9), lineWidth: 1.4)
                .background(Circle().fill(VeyoTheme.accent.opacity(0.12)))
                .frame(width: clamped, height: clamped)
            Circle()
                .fill(VeyoTheme.accent)
                .frame(width: 4, height: 4)
        }
    }

    // MARK: - Bottom Control Deck (Auto Face vs Manual Brush)

    private var bottomControlDeck: some View {
        Group {
            if activeTab == .autoFace {
                autoFaceControlDeck
            } else {
                manualBrushControlDeck
            }
        }
        .background(VeyoTheme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VeyoTheme.border)
                .frame(height: 0.7)
        }
    }

    // MARK: - Auto Face Beauty Deck

    private var autoFaceControlDeck: some View {
        VStack(spacing: 10) {
            if draftSettings.faceAdjustments.isEmpty && !isDetectingFaces {
                VStack(spacing: 8) {
                    Text("未在当前画面中检测到清晰人脸")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeTab = .manual
                        }
                    } label: {
                        Text("切换到手动液化画笔")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(VeyoTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                // Row 1: Face Picker Strip + 1-Tap Natural Preset
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if draftSettings.faceAdjustments.count > 1 {
                                let allSelected = selectedFaceID == nil
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedFaceID = nil
                                } label: {
                                    Text("全员 (\(draftSettings.faceAdjustments.count))")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(allSelected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(allSelected ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(Array(draftSettings.faceAdjustments.enumerated()), id: \.element.id) { idx, face in
                                let isSel = selectedFaceID == face.id
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedFaceID = face.id
                                } label: {
                                    HStack(spacing: 4) {
                                        if let data = detectedFaceAvatars[face.id], let uiImg = UIImage(data: data) {
                                            Image(uiImage: uiImg)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 22, height: 22)
                                                .clipShape(Circle())
                                        }
                                        Text("#\(idx + 1)")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        if !face.isDefault {
                                            Circle()
                                                .fill(isSel ? VeyoTheme.onAccent : VeyoTheme.accent)
                                                .frame(width: 5, height: 5)
                                        }
                                    }
                                    .foregroundStyle(isSel ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                    .padding(.leading, 3)
                                    .padding(.trailing, 8)
                                    .padding(.vertical, 3)
                                    .background(isSel ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // 1-Tap Natural Retouch Preset
                    Button {
                        applyNaturalFacePreset()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .bold))
                            Text("自然微调")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)

                // Row 2: Active Parameter Precision Slider
                HStack(spacing: 10) {
                    Text(selectedAutoParam.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 44, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { currentAutoParamValue(selectedAutoParam) },
                            set: { updateAutoParamValue($0, for: selectedAutoParam) }
                        ),
                        in: 0...100,
                        onEditingChanged: { editing in
                            isScrubbingAutoSlider = editing
                        }
                    )
                    .tint(VeyoTheme.accent)

                    Text("\(Int(currentAutoParamValue(selectedAutoParam).rounded()))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(VeyoTheme.accent)
                        .frame(width: 28, alignment: .trailing)
                }
                .padding(.horizontal, 16)

                // Row 3: 5 Auto Face Parameter Pills
                HStack(spacing: 6) {
                    ForEach(AutoFaceParam.allCases) { param in
                        let isSel = selectedAutoParam == param
                        let val = Int(currentAutoParamValue(param).rounded())
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedAutoParam = param
                        } label: {
                            VStack(spacing: 3) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: param.iconName)
                                        .font(.system(size: 15, weight: .semibold))
                                        .frame(width: 28, height: 22)
                                    if val > 0 {
                                        Circle()
                                            .fill(isSel ? VeyoTheme.onAccent : VeyoTheme.accent)
                                            .frame(width: 5, height: 5)
                                    }
                                }
                                Text(val > 0 ? "\(param.title) \(val)" : param.title)
                                    .font(.system(size: 10, weight: .bold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .foregroundStyle(isSel ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSel ? VeyoTheme.accent : VeyoTheme.controlSurface,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - Manual Brush Deck (Polished with Beginner Tips)

    private var manualBrushControlDeck: some View {
        VStack(spacing: 10) {
            // Beginner-friendly 1-line tip
            HStack(spacing: 6) {
                Image(systemName: "lightbulb.min")
                    .font(.system(size: 11))
                    .foregroundStyle(VeyoTheme.accent)
                Text(manualToolHint)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            // Sliders: Brush Size & Strength
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    Text("大小")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .frame(width: 30, alignment: .leading)

                    Slider(
                        value: $brushRadius,
                        in: 0.025...0.26,
                        onEditingChanged: { editing in
                            isAdjustingBrushSize = editing
                        }
                    )
                    .tint(VeyoTheme.accent)

                    Text("\(Int(((brushRadius - 0.025) / (0.26 - 0.025) * 99 + 1).rounded()))")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 28, alignment: .trailing)
                }

                HStack(spacing: 10) {
                    Text("力度")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .frame(width: 30, alignment: .leading)

                    Slider(value: $brushStrength, in: 0.10...1.0)
                        .tint(VeyoTheme.accent)

                    Text("\(Int((brushStrength * 100).rounded()))")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 28, alignment: .trailing)
                }
            }
            .padding(.horizontal, 16)

            // 4 Tool Buttons (Push / Pinch / Bloat / Restore)
            HStack(spacing: 8) {
                ForEach(PhotoLiquifyToolKind.allCases) { tool in
                    let isSelected = selectedTool == tool && !isPanningMode
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        selectedTool = tool
                        isPanningMode = false
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tool.iconName)
                                .font(.system(size: 16, weight: .semibold))
                            Text(tool.title)
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            isSelected ? VeyoTheme.accent : VeyoTheme.controlSurface,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
    }

    // MARK: - Face Detection & Auto-Param Helpers

    private func runFaceDetection(on cgImage: CGImage) {
        isDetectingFaces = true
        let existing = draftSettings.faceAdjustments
        let box = SendableCGImageForLiquify(image: cgImage)
        Task.detached(priority: .userInitiated) {
            let detector = PhotoLiquifyFaceAnchorDetector()
            let detected = detector.detectFaces(in: box.image, existingAdjustments: existing)
            await MainActor.run {
                isDetectingFaces = false
                if !detected.isEmpty {
                    draftSettings.faceAdjustments = detected.map(\.adjustment)
                    var avatars: [UUID: Data] = [:]
                    for d in detected {
                        if let data = d.avatarJPEGData {
                            avatars[d.id] = data
                        }
                    }
                    detectedFaceAvatars = avatars
                    // For solo portrait, auto-select that face; for group photos, default to 全员
                    if detected.count == 1 {
                        selectedFaceID = detected[0].id
                    } else {
                        selectedFaceID = nil
                    }
                    renderPreviewImage()
                }
            }
        }
    }

    private func targetFaceIndices() -> [Int] {
        if let selID = selectedFaceID,
           let idx = draftSettings.faceAdjustments.firstIndex(where: { $0.id == selID }) {
            return [idx]
        }
        return Array(draftSettings.faceAdjustments.indices)
    }

    private func currentAutoParamValue(_ param: AutoFaceParam) -> Double {
        let indices = targetFaceIndices()
        guard !indices.isEmpty else { return 0 }
        let sum = indices.reduce(0.0) { acc, i in
            let f = draftSettings.faceAdjustments[i]
            switch param {
            case .slimFace: return acc + f.slimFace
            case .jawline: return acc + f.jawline
            case .eyeEnlarge: return acc + f.eyeEnlarge
            case .slimNose: return acc + f.slimNose
            case .smallFace: return acc + f.smallFace
            }
        }
        return sum / Double(indices.count)
    }

    private func updateAutoParamValue(_ value: Double, for param: AutoFaceParam) {
        let indices = targetFaceIndices()
        guard !indices.isEmpty else { return }
        draftSettings.isEnabled = true
        for i in indices {
            switch param {
            case .slimFace: draftSettings.faceAdjustments[i].slimFace = value
            case .jawline: draftSettings.faceAdjustments[i].jawline = value
            case .eyeEnlarge: draftSettings.faceAdjustments[i].eyeEnlarge = value
            case .slimNose: draftSettings.faceAdjustments[i].slimNose = value
            case .smallFace: draftSettings.faceAdjustments[i].smallFace = value
            }
        }
        renderPreviewImage()
    }

    private func applyNaturalFacePreset() {
        let indices = targetFaceIndices()
        guard !indices.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        draftSettings.isEnabled = true
        for i in indices {
            draftSettings.faceAdjustments[i].slimFace = 32
            draftSettings.faceAdjustments[i].jawline = 22
            draftSettings.faceAdjustments[i].eyeEnlarge = 18
            draftSettings.faceAdjustments[i].slimNose = 16
            draftSettings.faceAdjustments[i].smallFace = 12
        }
        renderPreviewImage()
    }

    private func focusOnFace(_ face: PhotoLiquifyFaceAdjustment, stageSize: CGSize, fitRect: CGRect) {
        let facePxW = max(24, CGFloat(face.boxWidth) * fitRect.width)
        let targetZoom = min(max((stageSize.width * 0.42) / facePxW, 1.8), 5.5)
        let faceStageX = fitRect.minX + CGFloat(face.faceCenter.x) * fitRect.width
        let faceStageY = fitRect.minY + CGFloat(face.faceCenter.y) * fitRect.height
        let dx = (stageSize.width * 0.5 - faceStageX) * targetZoom
        let dy = (stageSize.height * 0.5 - faceStageY) * targetZoom

        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            zoomScale = targetZoom
            lastZoomScale = targetZoom
            panOffset = CGSize(width: dx, height: dy)
            lastPanOffset = panOffset
        }
    }

    private func resetViewport() {
        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
            zoomScale = 1.0
            lastZoomScale = 1.0
            panOffset = .zero
            lastPanOffset = .zero
            isPanningMode = false
        }
    }

    // MARK: - Live GPU Render & Undo/Redo

    private func renderPreviewImage() {
        guard let baseCIImage else { return }
        var effective = draftSettings
        if let activeStroke {
            effective.isEnabled = true
            effective.strokes.append(activeStroke)
        }
        if effective.isDefault {
            displayImage = baseImage
            return
        }
        let warpedCI = processor.apply(to: baseCIImage, settings: effective)
        if let cg = ciContext.createCGImage(
            warpedCI,
            from: warpedCI.extent,
            format: .RGBA8,
            colorSpace: colorSpace
        ) {
            displayImage = UIImage(cgImage: cg)
        }
    }

    private func performUndo() {
        guard let popped = draftSettings.strokes.popLast() else { return }
        redoStack.append(popped)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderPreviewImage()
    }

    private func performRedo() {
        guard let restored = redoStack.popLast() else { return }
        draftSettings.strokes.append(restored)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        renderPreviewImage()
    }

    // MARK: - Coordinate Mapping (Screen Touch -> Normalized Image UV)

    private func normalizedImagePoint(
        from screenPoint: CGPoint,
        stageSize: CGSize,
        fitRect: CGRect
    ) -> PhotoLiquifyPoint? {
        guard fitRect.width > 1, fitRect.height > 1 else { return nil }
        let centerX = stageSize.width * 0.5
        let centerY = stageSize.height * 0.5
        let unpannedX = screenPoint.x - panOffset.width
        let unpannedY = screenPoint.y - panOffset.height
        let stageX = (unpannedX - centerX) / zoomScale + centerX
        let stageY = (unpannedY - centerY) / zoomScale + centerY

        let nx = (stageX - fitRect.minX) / fitRect.width
        let ny = (stageY - fitRect.minY) / fitRect.height
        guard nx >= -0.05 && nx <= 1.05 && ny >= -0.05 && ny <= 1.05 else {
            return nil
        }
        return PhotoLiquifyPoint(x: Double(nx), y: Double(ny))
    }

    private func aspectFitRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let imgAspect = imageSize.width / imageSize.height
        let containerAspect = containerSize.width / containerSize.height
        let drawSize: CGSize
        if containerAspect > imgAspect {
            let h = containerSize.height
            drawSize = CGSize(width: h * imgAspect, height: h)
        } else {
            let w = containerSize.width
            drawSize = CGSize(width: w, height: w / imgAspect)
        }
        return CGRect(
            x: (containerSize.width - drawSize.width) * 0.5,
            y: (containerSize.height - drawSize.height) * 0.5,
            width: drawSize.width,
            height: drawSize.height
        )
    }
}
