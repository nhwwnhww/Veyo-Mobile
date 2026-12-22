import CoreImage
import Metal
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

private enum LiquifyStudioTab: String, CaseIterable, Identifiable {
    case autoFace
    case autoBody
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .autoFace: return "美颜"
        case .autoBody: return "瘦身"
        case .manual: return "手动"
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

private enum AutoBodyParam: String, CaseIterable, Identifiable {
    case slimWaist
    case slimLegs
    case elongateLegs
    case smallHead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .slimWaist: return "瘦腰"
        case .slimLegs: return "瘦腿"
        case .elongateLegs: return "长腿"
        case .smallHead: return "小头"
        }
    }

    var iconName: String {
        switch self {
        case .slimWaist: return "figure.stand"
        case .slimLegs: return "figure.walk"
        case .elongateLegs: return "arrow.up.and.down"
        case .smallHead: return "person.crop.circle"
        }
    }

    var requiresLegs: Bool {
        self == .slimLegs || self == .elongateLegs
    }
}

private struct SendableCGImageForLiquify: @unchecked Sendable {
    let image: CGImage
}

/// Full-screen interactive GPU Liquify Studio:
/// - Phase 1: Manual GPU Liquify Brush (Push / Pinch / Bloat / Restore)
/// - Phase 2: On-device Vision AI Auto Face Liquify (aesthetically calibrated curve + multi-face selector)
/// - Phase 3: On-device Vision AI Auto Body Liquify (瘦腰 / 瘦腿 / 长腿 / 小头) + Background Straight-Line Protection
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
    @State private var isDetectingAI = false
    @State private var detectedFaceAvatars: [UUID: Data] = [:]
    @State private var selectedFaceID: UUID? // nil = All faces (全员)
    @State private var selectedAutoFaceParam: AutoFaceParam = .slimFace

    // Auto Body state (Phase 3)
    @State private var detectedBodyAvatars: [UUID: Data] = [:]
    @State private var selectedBodyID: UUID? // nil = All bodies (全员)
    @State private var selectedAutoBodyParam: AutoBodyParam = .slimWaist

    // Background Straight-Line Protection mask (Phase 3)
    @State private var personMaskGrid: [Float]?

    @State private var isScrubbingAutoSlider = false
    @State private var showSubjectBoxes = true

    // Manual Brush state
    @State private var selectedTool: PhotoLiquifyToolKind = .push
    @State private var brushRadius: Double = 0.09
    @State private var brushStrength: Double = 0.55
    @State private var activeStroke: PhotoLiquifyStroke?
    @State private var cursorScreenPoint: CGPoint?
    @State private var isAdjustingBrushSize = false
    @State private var isComparingOriginal = false

    // Zoom & pan state (1x...7.5x) for precision face/detail work
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var isPanningMode = false
    @State private var isFocusZoomActive = false

    private let gridSize = 224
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
                    runOnDeviceVisionAnalysis(on: cg)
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

            // Tri-mode switcher: 美颜 | 瘦身 | 手动
            HStack(spacing: 2) {
                ForEach(LiquifyStudioTab.allCases) { tab in
                    let active = activeTab == tab
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeTab = tab
                            if tab != .manual {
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
                           showSubjectBoxes,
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

                        // Interactive Body Selection Overlays in Auto Body mode (Phase 3)
                        if activeTab == .autoBody,
                           showSubjectBoxes,
                           !isScrubbingAutoSlider,
                           !isComparingOriginal,
                           !draftSettings.bodyAdjustments.isEmpty {
                            ForEach(Array(draftSettings.bodyAdjustments.enumerated()), id: \.element.id) { idx, body in
                                let isSelected = selectedBodyID == nil || selectedBodyID == body.id
                                let isPrimarySelected = selectedBodyID == body.id
                                let rect = CGRect(
                                    x: fitRect.minX + CGFloat(body.boxX) * fitRect.width,
                                    y: fitRect.minY + CGFloat(body.boxY) * fitRect.height,
                                    width: max(22, CGFloat(body.boxWidth) * fitRect.width),
                                    height: max(30, CGFloat(body.boxHeight) * fitRect.height)
                                )

                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedBodyID = (selectedBodyID == body.id) ? nil : body.id
                                } label: {
                                    ZStack(alignment: .topLeading) {
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(
                                                isPrimarySelected ? VeyoTheme.accent : Color.white.opacity(isSelected ? 0.65 : 0.22),
                                                style: StrokeStyle(lineWidth: isPrimarySelected ? (2.0 / zoomScale) : (1.1 / zoomScale), dash: [5 / zoomScale, 3 / zoomScale])
                                            )
                                            .frame(width: rect.width, height: rect.height)

                                        if draftSettings.bodyAdjustments.count > 1 || !body.isDefault {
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

                // Top status pill (Compare / Detecting)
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
                    } else if isDetectingAI && activeTab != .manual {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.65).tint(.white)
                            Text("正在识别面部与人体关键点…")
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
                    HStack(spacing: 6) {
                        // Focus on selected face / body or manual zoom-pan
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
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(VeyoTheme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else if activeTab == .autoBody, let selID = selectedBodyID,
                                  let body = draftSettings.bodyAdjustments.first(where: { $0.id == selID }) {
                            Button {
                                focusOnBody(body, stageSize: stageSize, fitRect: fitRect)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "scope")
                                    Text("放大看此人")
                                }
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(VeyoTheme.onAccent)
                                .padding(.horizontal, 9)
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
                                .padding(.horizontal, 9)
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
                                Text("复位")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.68), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        // Phase 3: Background Straight-Line Protection toggle
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            draftSettings.protectBackground.toggle()
                            renderPreviewImage()
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: draftSettings.protectBackground ? "shield.checkered" : "shield")
                                Text("背景保护")
                            }
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(draftSettings.protectBackground ? VeyoTheme.onAccent : .white.opacity(0.9))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(
                                draftSettings.protectBackground ? VeyoTheme.accent : Color.black.opacity(0.68),
                                in: Capsule()
                            )
                            .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)

                        if activeTab != .manual {
                            Button {
                                showSubjectBoxes.toggle()
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } label: {
                                Image(systemName: showSubjectBoxes ? "viewfinder" : "viewfinder.circle")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(showSubjectBoxes ? VeyoTheme.accent : .white.opacity(0.7))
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
                                Text("重置")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(Color.black.opacity(0.68), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }

                        // Press-and-hold Compare Original pill
                        HStack(spacing: 3) {
                            Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                            Text("对比")
                        }
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(isComparingOriginal ? VeyoTheme.onAccent : .white)
                        .padding(.horizontal, 9)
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
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }
            }
            .onChange(of: activeTab) { oldTab, newTab in
                handleTabChanged(from: oldTab, to: newTab, stageSize: stageSize, fitRect: fitRect)
            }
            .onChange(of: selectedFaceID) { _, newID in
                guard isFocusZoomActive, activeTab == .autoFace, zoomScale > 1.05 else { return }
                guard let newID,
                      let face = draftSettings.faceAdjustments.first(where: { $0.id == newID }) else {
                    return
                }
                focusOnFace(face, stageSize: stageSize, fitRect: fitRect)
            }
            .onChange(of: selectedBodyID) { _, newID in
                guard isFocusZoomActive, activeTab == .autoBody, zoomScale > 1.05 else { return }
                guard let newID,
                      let body = draftSettings.bodyAdjustments.first(where: { $0.id == newID }) else {
                    return
                }
                focusOnBody(body, stageSize: stageSize, fitRect: fitRect)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: activeTab != .manual ? 6 : 0)
                    .onChanged { value in
                        if activeTab != .manual || isPanningMode {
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
                        if activeTab != .manual || isPanningMode {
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
                            isFocusZoomActive = false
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

    // MARK: - Bottom Control Deck

    private var bottomControlDeck: some View {
        Group {
            switch activeTab {
            case .autoFace:
                autoFaceControlDeck
            case .autoBody:
                autoBodyControlDeck
            case .manual:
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
            if draftSettings.faceAdjustments.isEmpty && !isDetectingAI {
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

                // Row 2: Active Face Parameter Slider
                HStack(spacing: 10) {
                    Text(selectedAutoFaceParam.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .frame(width: 44, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { currentAutoFaceValue(selectedAutoFaceParam) },
                            set: { updateAutoFaceValue($0, for: selectedAutoFaceParam) }
                        ),
                        in: 0...100,
                        onEditingChanged: { editing in
                            isScrubbingAutoSlider = editing
                        }
                    )
                    .tint(VeyoTheme.accent)

                    Text("\(Int(currentAutoFaceValue(selectedAutoFaceParam).rounded()))")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(VeyoTheme.accent)
                        .frame(width: 28, alignment: .trailing)
                }
                .padding(.horizontal, 16)

                // Row 3: 5 Auto Face Parameter Pills
                HStack(spacing: 6) {
                    ForEach(AutoFaceParam.allCases) { param in
                        let isSel = selectedAutoFaceParam == param
                        let val = Int(currentAutoFaceValue(param).rounded())
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedAutoFaceParam = param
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

    // MARK: - Phase 3: Auto Body Liquify Deck

    private var selectedBodiesHaveLegs: Bool {
        targetBodyIndices().contains { draftSettings.bodyAdjustments[$0].hasLegs }
    }

    private var autoBodyControlDeck: some View {
        VStack(spacing: 10) {
            if draftSettings.bodyAdjustments.isEmpty && !isDetectingAI {
                VStack(spacing: 8) {
                    Text("未在当前画面中检测到清晰人体骨骼")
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
                // Row 1: Body Picker Strip + 1-Tap Natural Body Preset
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            if draftSettings.bodyAdjustments.count > 1 {
                                let allSelected = selectedBodyID == nil
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedBodyID = nil
                                } label: {
                                    Text("全员 (\(draftSettings.bodyAdjustments.count))")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(allSelected ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(allSelected ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(Array(draftSettings.bodyAdjustments.enumerated()), id: \.element.id) { idx, body in
                                let isSel = selectedBodyID == body.id
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selectedBodyID = body.id
                                } label: {
                                    HStack(spacing: 4) {
                                        if let data = detectedBodyAvatars[body.id], let uiImg = UIImage(data: data) {
                                            Image(uiImage: uiImg)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 22, height: 22)
                                                .clipShape(Circle())
                                        }
                                        Text("#\(idx + 1)")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        if !body.isDefault {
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

                    Button {
                        applyNaturalBodyPreset()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .bold))
                            Text("自然塑形")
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

                // Row 2: Active Body Parameter Slider (or leg-missing hint)
                let paramUnavailable = selectedAutoBodyParam.requiresLegs && !selectedBodiesHaveLegs
                if paramUnavailable {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textMuted)
                        Text("当前人物仅识别到上半身，「\(selectedAutoBodyParam.title)」需包含腿部的全身或半身照")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                } else {
                    HStack(spacing: 10) {
                        Text(selectedAutoBodyParam.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .frame(width: 44, alignment: .leading)

                        Slider(
                            value: Binding(
                                get: { currentAutoBodyValue(selectedAutoBodyParam) },
                                set: { updateAutoBodyValue($0, for: selectedAutoBodyParam) }
                            ),
                            in: 0...100,
                            onEditingChanged: { editing in
                                isScrubbingAutoSlider = editing
                            }
                        )
                        .tint(VeyoTheme.accent)

                        Text("\(Int(currentAutoBodyValue(selectedAutoBodyParam).rounded()))")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                            .frame(width: 28, alignment: .trailing)
                    }
                    .padding(.horizontal, 16)
                }

                // Row 3: 4 Auto Body Parameter Pills
                HStack(spacing: 8) {
                    ForEach(AutoBodyParam.allCases) { param in
                        let isSel = selectedAutoBodyParam == param
                        let val = Int(currentAutoBodyValue(param).rounded())
                        let dimmed = param.requiresLegs && !selectedBodiesHaveLegs
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedAutoBodyParam = param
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
                                    .font(.system(size: 10.5, weight: .bold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isSel ? VeyoTheme.onAccent : (dimmed ? VeyoTheme.textMuted : VeyoTheme.textSecondary))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSel ? VeyoTheme.accent : VeyoTheme.controlSurface,
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                            )
                            .opacity(dimmed && !isSel ? 0.55 : 1.0)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
    }

    // MARK: - Manual Brush Deck

    private var manualBrushControlDeck: some View {
        VStack(spacing: 10) {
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

    // MARK: - On-Device Vision Analysis (Faces + Body Pose + Person Mask)

    private func runOnDeviceVisionAnalysis(on cgImage: CGImage) {
        isDetectingAI = true
        let existingFaces = draftSettings.faceAdjustments
        let existingBodies = draftSettings.bodyAdjustments
        let maskGrid = gridSize
        let box = SendableCGImageForLiquify(image: cgImage)

        Task.detached(priority: .userInitiated) {
            let faces = PhotoLiquifyFaceAnchorDetector().detectFaces(in: box.image, existingAdjustments: existingFaces)
            let personMask = PhotoLiquifyPersonMaskGenerator().generateMask(from: box.image, gridSize: maskGrid)
            let bodies = PhotoLiquifyBodyAnchorDetector().detectBodies(
                in: box.image,
                personMask: personMask,
                maskGridSize: maskGrid,
                existingAdjustments: existingBodies
            )

            await MainActor.run {
                isDetectingAI = false
                personMaskGrid = personMask

                if !faces.isEmpty {
                    draftSettings.faceAdjustments = faces.map(\.adjustment)
                    var fAvatars: [UUID: Data] = [:]
                    for f in faces {
                        if let data = f.avatarJPEGData { fAvatars[f.id] = data }
                    }
                    detectedFaceAvatars = fAvatars
                    selectedFaceID = (faces.count == 1) ? faces[0].id : nil
                }

                if !bodies.isEmpty {
                    draftSettings.bodyAdjustments = bodies.map(\.adjustment)
                    var bAvatars: [UUID: Data] = [:]
                    for b in bodies {
                        if let data = b.avatarJPEGData { bAvatars[b.id] = data }
                    }
                    detectedBodyAvatars = bAvatars
                    selectedBodyID = (bodies.count == 1) ? bodies[0].id : nil
                }

                renderPreviewImage()
            }
        }
    }

    // MARK: - Auto Face Helpers

    private func targetFaceIndices() -> [Int] {
        if let selID = selectedFaceID,
           let idx = draftSettings.faceAdjustments.firstIndex(where: { $0.id == selID }) {
            return [idx]
        }
        return Array(draftSettings.faceAdjustments.indices)
    }

    private func currentAutoFaceValue(_ param: AutoFaceParam) -> Double {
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

    private func updateAutoFaceValue(_ value: Double, for param: AutoFaceParam) {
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
            draftSettings.faceAdjustments[i].slimFace = 28
            draftSettings.faceAdjustments[i].jawline = 22
            draftSettings.faceAdjustments[i].eyeEnlarge = 18
            draftSettings.faceAdjustments[i].slimNose = 16
            draftSettings.faceAdjustments[i].smallFace = 15
        }
        renderPreviewImage()
    }

    // MARK: - Auto Body Helpers (Phase 3)

    private func targetBodyIndices() -> [Int] {
        if let selID = selectedBodyID,
           let idx = draftSettings.bodyAdjustments.firstIndex(where: { $0.id == selID }) {
            return [idx]
        }
        return Array(draftSettings.bodyAdjustments.indices)
    }

    private func currentAutoBodyValue(_ param: AutoBodyParam) -> Double {
        let indices = targetBodyIndices()
        guard !indices.isEmpty else { return 0 }
        let sum = indices.reduce(0.0) { acc, i in
            let b = draftSettings.bodyAdjustments[i]
            switch param {
            case .slimWaist: return acc + b.slimWaist
            case .slimLegs: return acc + b.slimLegs
            case .elongateLegs: return acc + b.elongateLegs
            case .smallHead: return acc + b.smallHead
            }
        }
        return sum / Double(indices.count)
    }

    private func updateAutoBodyValue(_ value: Double, for param: AutoBodyParam) {
        let indices = targetBodyIndices()
        guard !indices.isEmpty else { return }
        draftSettings.isEnabled = true
        for i in indices {
            switch param {
            case .slimWaist: draftSettings.bodyAdjustments[i].slimWaist = value
            case .slimLegs: draftSettings.bodyAdjustments[i].slimLegs = value
            case .elongateLegs: draftSettings.bodyAdjustments[i].elongateLegs = value
            case .smallHead: draftSettings.bodyAdjustments[i].smallHead = value
            }
        }
        renderPreviewImage()
    }

    private func applyNaturalBodyPreset() {
        let indices = targetBodyIndices()
        guard !indices.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        draftSettings.isEnabled = true
        draftSettings.protectBackground = true
        for i in indices {
            draftSettings.bodyAdjustments[i].slimWaist = 28
            draftSettings.bodyAdjustments[i].smallHead = 18
            if draftSettings.bodyAdjustments[i].hasLegs {
                draftSettings.bodyAdjustments[i].slimLegs = 26
                draftSettings.bodyAdjustments[i].elongateLegs = 24
            }
        }
        renderPreviewImage()
    }

    // MARK: - Viewport Focus & Reset

    private func focusOnFace(_ face: PhotoLiquifyFaceAdjustment, stageSize: CGSize, fitRect: CGRect) {
        focusOnNormalizedRect(
            centerX: face.faceCenter.x,
            centerY: face.faceCenter.y,
            boxWidth: face.boxWidth,
            boxHeight: face.boxHeight,
            targetFill: 0.42,
            minZoom: 1.8,
            stageSize: stageSize,
            fitRect: fitRect
        )
    }

    private func focusOnBody(_ body: PhotoLiquifyBodyAdjustment, stageSize: CGSize, fitRect: CGRect) {
        focusOnNormalizedRect(
            centerX: body.torsoCenter.x,
            centerY: body.boxY + body.boxHeight * 0.5,
            boxWidth: body.boxWidth,
            boxHeight: body.boxHeight,
            targetFill: 0.68,
            minZoom: 1.35,
            stageSize: stageSize,
            fitRect: fitRect
        )
    }

    private func handleTabChanged(
        from oldTab: LiquifyStudioTab,
        to newTab: LiquifyStudioTab,
        stageSize: CGSize,
        fitRect: CGRect
    ) {
        let shouldFollowFocus = isFocusZoomActive && zoomScale > 1.05

        switch (oldTab, newTab) {
        case (.autoFace, .autoBody):
            guard let faceID = selectedFaceID,
                  let face = draftSettings.faceAdjustments.first(where: { $0.id == faceID }) else {
                return
            }
            if let matchedBodyID = matchingLiquifyBodyID(for: face, in: draftSettings.bodyAdjustments) {
                if selectedBodyID != matchedBodyID {
                    selectedBodyID = matchedBodyID
                } else if shouldFollowFocus,
                          let body = draftSettings.bodyAdjustments.first(where: { $0.id == matchedBodyID }) {
                    focusOnBody(body, stageSize: stageSize, fitRect: fitRect)
                }
            } else if shouldFollowFocus,
                      let selID = selectedBodyID,
                      let body = draftSettings.bodyAdjustments.first(where: { $0.id == selID }) {
                focusOnBody(body, stageSize: stageSize, fitRect: fitRect)
            }

        case (.autoBody, .autoFace):
            guard let bodyID = selectedBodyID,
                  let body = draftSettings.bodyAdjustments.first(where: { $0.id == bodyID }) else {
                return
            }
            if let matchedFaceID = matchingLiquifyFaceID(for: body, in: draftSettings.faceAdjustments) {
                if selectedFaceID != matchedFaceID {
                    selectedFaceID = matchedFaceID
                } else if shouldFollowFocus,
                          let face = draftSettings.faceAdjustments.first(where: { $0.id == matchedFaceID }) {
                    focusOnFace(face, stageSize: stageSize, fitRect: fitRect)
                }
            } else if shouldFollowFocus,
                      let selID = selectedFaceID,
                      let face = draftSettings.faceAdjustments.first(where: { $0.id == selID }) {
                focusOnFace(face, stageSize: stageSize, fitRect: fitRect)
            }

        default:
            break
        }
    }

    private func matchingLiquifyBodyID(
        for face: PhotoLiquifyFaceAdjustment,
        in bodies: [PhotoLiquifyBodyAdjustment]
    ) -> UUID? {
        var bestID: UUID? = nil
        var bestScore: Double = .greatestFiniteMagnitude
        for body in bodies {
            guard let score = liquifyFaceBodyMatchScore(face: face, body: body) else { continue }
            if score < bestScore {
                bestScore = score
                bestID = body.id
            }
        }
        return bestID
    }

    private func matchingLiquifyFaceID(
        for body: PhotoLiquifyBodyAdjustment,
        in faces: [PhotoLiquifyFaceAdjustment]
    ) -> UUID? {
        var bestID: UUID? = nil
        var bestScore: Double = .greatestFiniteMagnitude
        for face in faces {
            guard let score = liquifyFaceBodyMatchScore(face: face, body: body) else { continue }
            if score < bestScore {
                bestScore = score
                bestID = face.id
            }
        }
        return bestID
    }

    private func liquifyFaceBodyMatchScore(
        face: PhotoLiquifyFaceAdjustment,
        body: PhotoLiquifyBodyAdjustment
    ) -> Double? {
        let dx = face.faceCenter.x - body.headCenter.x
        let dy = face.faceCenter.y - body.headCenter.y
        let dist = hypot(dx, dy)

        let refRadius = max(face.faceRadius, body.headRadius, 0.03)
        let padX = max(body.boxWidth * 0.15, refRadius * 0.8)
        let padY = max(body.boxHeight * 0.12, refRadius * 1.2)
        let inUpperBodyBounds =
            face.faceCenter.x >= (body.boxX - padX) &&
            face.faceCenter.x <= (body.boxX + body.boxWidth + padX) &&
            face.faceCenter.y >= (body.boxY - padY) &&
            face.faceCenter.y <= (body.boxY + body.boxHeight * 0.55 + padY)

        let maxAllowedDist = max(0.18, refRadius * 4.5)
        guard dist <= maxAllowedDist || inUpperBodyBounds else {
            return nil
        }
        return inUpperBodyBounds ? dist * 0.75 : dist
    }

    private func focusOnNormalizedRect(
        centerX: Double,
        centerY: Double,
        boxWidth: Double,
        boxHeight: Double,
        targetFill: CGFloat,
        minZoom: CGFloat,
        stageSize: CGSize,
        fitRect: CGRect
    ) {
        let boxPxW = max(16, CGFloat(boxWidth) * fitRect.width)
        let boxPxH = max(16, CGFloat(boxHeight) * fitRect.height)
        let scaleForW = (stageSize.width * targetFill) / boxPxW
        let scaleForH = (stageSize.height * targetFill) / boxPxH
        let targetZoom = min(max(min(scaleForW, scaleForH), minZoom), 7.5)
        let stageX = fitRect.minX + CGFloat(centerX) * fitRect.width
        let stageY = fitRect.minY + CGFloat(centerY) * fitRect.height
        let dx = (stageSize.width * 0.5 - stageX) * targetZoom
        let dy = (stageSize.height * 0.5 - stageY) * targetZoom

        isFocusZoomActive = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
            zoomScale = targetZoom
            lastZoomScale = targetZoom
            panOffset = CGSize(width: dx, height: dy)
            lastPanOffset = panOffset
        }
    }

    private func resetViewport() {
        isFocusZoomActive = false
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
        let warpedCI = processor.apply(
            to: baseCIImage,
            settings: effective,
            personMask: personMaskGrid
        )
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
