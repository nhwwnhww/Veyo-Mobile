import CoreImage
import Metal
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

/// Full-screen interactive GPU Liquify Studio (Phase 1: Manual Push / Pinch / Bloat / Restore).
/// All edits are stored non-destructively in `PhotoGradeSettings.liquify` (normalized coordinates)
/// so preview and full-resolution export render identically through `PhotoLiquifyProcessor`.
struct PhotoLiquifyView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DarkroomViewModel

    @State private var baseImage: UIImage?
    @State private var baseCIImage: CIImage?
    @State private var displayImage: UIImage?

    @State private var draftSettings: PhotoLiquifySettings = .default
    @State private var redoStack: [PhotoLiquifyStroke] = []

    @State private var selectedTool: PhotoLiquifyToolKind = .push
    @State private var brushRadius: Double = 0.09
    @State private var brushStrength: Double = 0.55

    // Active drag stroke & visual cursor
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

    // Shared GPU rendering resources
    private let processor = PhotoLiquifyProcessor(gridSize: 160)
    private let ciContext: CIContext = {
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: [.cacheIntermediates: false])
        }
        return CIContext(options: [.cacheIntermediates: false])
    }()
    private let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    private var canUndo: Bool { !draftSettings.strokes.isEmpty }
    private var canRedo: Bool { !redoStack.isEmpty }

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
                }
                renderPreviewImage()
            }
        }
    }

    // MARK: - Top Navigation Bar

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            Button("取消") {
                dismiss()
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(VeyoTheme.textSecondary)
            .buttonStyle(.plain)

            Spacer()

            HStack(spacing: 6) {
                Text("液化")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                if !draftSettings.strokes.isEmpty {
                    Text("\(draftSettings.strokes.count) 笔")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(VeyoTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(VeyoTheme.accent.opacity(0.15), in: Capsule())
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    performUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(canUndo ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 30, height: 30)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canUndo)

                Button {
                    performRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(canRedo ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 30, height: 30)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(!canRedo)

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
                    Image(uiImage: shownImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: stageSize.width, height: stageSize.height)
                        .scaleEffect(zoomScale)
                        .offset(panOffset)
                        .clipped()
                } else {
                    ProgressView().tint(VeyoTheme.accent)
                }

                // Live brush ring under finger while painting
                if let pt = cursorScreenPoint, !isPanningMode, !isComparingOriginal {
                    brushCursorOverlay(diameter: brushDiameterPx)
                        .position(pt)
                        .allowsHitTesting(false)
                }

                // Center preview ring while scrubbing Brush Size slider
                if isAdjustingBrushSize {
                    brushCursorOverlay(diameter: brushDiameterPx)
                        .position(x: stageSize.width * 0.5, y: stageSize.height * 0.5)
                        .allowsHitTesting(false)
                }

                // Original comparison badge
                if isComparingOriginal {
                    VStack {
                        Text("原图对比中")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 0.8))
                            .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Bottom floating canvas utilities (Zoom / Pan toggle + Hold-to-Compare)
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        // Zoom reset / Pan toggle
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

                        if zoomScale > 1.02 || panOffset != .zero {
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                                    zoomScale = 1.0
                                    lastZoomScale = 1.0
                                    panOffset = .zero
                                    lastPanOffset = .zero
                                    isPanningMode = false
                                }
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

                        Spacer()

                        if !draftSettings.strokes.isEmpty {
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
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if isPanningMode {
                            panOffset = CGSize(
                                width: lastPanOffset.width + value.translation.width,
                                height: lastPanOffset.height + value.translation.height
                            )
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
                        if isPanningMode {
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

    // MARK: - Bottom Tool & Brush Sliders Deck

    private var bottomControlDeck: some View {
        VStack(spacing: 12) {
            // Sliders: Brush Size & Strength
            VStack(spacing: 8) {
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
            .padding(.top, 12)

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
        .background(VeyoTheme.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(VeyoTheme.border)
                .frame(height: 0.7)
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
        // Invert SwiftUI `.scaleEffect(zoomScale)` (anchored at center) + `.offset(panOffset)`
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
