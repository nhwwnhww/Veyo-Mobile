import CoreGraphics
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

// MARK: - Tone Curve Panel (`曲线`)

struct PhotoToneCurvePanelView: View {
    @Binding var toneCurve: ToneCurveSettings
    @Binding var activeChannel: ToneCurveChannel
    let histogram: [Float]
    let onCommit: () -> Void

    var body: some View {
        let curve = toneCurve

        VStack(spacing: 10) {
            // Top bar: 4 colored channel circles + Preset menu + Eye bypass + Reset
            HStack(spacing: 8) {
                ForEach(ToneCurveChannel.allCases) { channel in
                    let isSelected = activeChannel == channel
                    let isModified = curve.isChannelModified(channel)
                    Button {
                        activeChannel = channel
                    } label: {
                        VStack(spacing: 2) {
                            Circle()
                                .fill(channelColor(channel))
                                .frame(width: 18, height: 18)
                                .overlay(
                                    Circle()
                                        .stroke(isSelected ? VeyoTheme.textPrimary : VeyoTheme.border, lineWidth: isSelected ? 2.5 : 1)
                                )
                            Circle()
                                .fill(isModified ? VeyoTheme.accent : Color.clear)
                                .frame(width: 4, height: 4)
                        }
                        .frame(width: 30, height: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(channel.title) 通道")
                }

                Menu {
                    ForEach(ToneCurvePreset.allCases) { preset in
                        Button(preset.title) {
                            var updated = toneCurve
                            updated.applyPreset(preset)
                            toneCurve = updated
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onCommit()
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("预设")
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(VeyoTheme.controlSurface, in: Capsule())
                }

                Spacer(minLength: 4)

                Button {
                    var updated = toneCurve
                    updated.isEnabled.toggle()
                    toneCurve = updated
                    onCommit()
                } label: {
                    Image(systemName: curve.isEnabled ? "eye.fill" : "eye.slash")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(curve.isEnabled ? VeyoTheme.accent : VeyoTheme.textMuted)
                        .frame(width: 28, height: 28)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("曲线旁路开关")

                Button {
                    var updated = toneCurve
                    if updated.isChannelModified(activeChannel) {
                        updated.reset(channel: activeChannel)
                    } else {
                        updated.resetAll()
                    }
                    toneCurve = updated
                    onCommit()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(!curve.isDefault ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                        .frame(width: 28, height: 28)
                        .background(VeyoTheme.controlSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(curve.isDefault)
                .accessibilityLabel("重置曲线")
            }

            // Interactive 4x4 Tone Curve Canvas
            ToneCurveCanvasView(
                toneCurve: curve,
                activeChannel: activeChannel,
                histogram: histogram,
                onChangePoints: { newPoints in
                    var updated = toneCurve
                    updated.setPoints(newPoints, for: activeChannel)
                    toneCurve = updated
                },
                onCommit: onCommit
            )
            .frame(height: 185)
            .opacity(curve.isEnabled ? 1.0 : 0.45)

            // Bottom compact slider: Refine Saturation
            VStack(spacing: 4) {
                HStack {
                    Text("优化饱和度")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                    Text("\(Int(curve.refineSaturation.rounded()))")
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.accent)
                }

                VeyoPrecisionSlider(
                    value: Binding(
                        get: { toneCurve.refineSaturation },
                        set: { newVal in
                            var updated = toneCurve
                            updated.refineSaturation = min(max(newVal, 0.0), 100.0)
                            toneCurve = updated
                        }
                    ),
                    range: 0...100,
                    step: 1,
                    onEditingChanged: { editing in
                        if !editing {
                            onCommit()
                        }
                    }
                )
            }
            .padding(.horizontal, 4)
        }
    }

    private func channelColor(_ channel: ToneCurveChannel) -> Color {
        switch channel {
        case .rgb: return VeyoTheme.textPrimary
        case .red: return Color(red: 0.96, green: 0.28, blue: 0.26)
        case .green: return Color(red: 0.28, green: 0.84, blue: 0.42)
        case .blue: return Color(red: 0.30, green: 0.58, blue: 0.98)
        }
    }
}

private struct ToneCurveCanvasView: View {
    let toneCurve: ToneCurveSettings
    let activeChannel: ToneCurveChannel
    let histogram: [Float]
    let onChangePoints: ([ToneCurvePoint]) -> Void
    let onCommit: () -> Void

    @State private var draggingPointID: UUID?
    @State private var draggingCoordText: String?

    private let hitRadius: CGFloat = 26 // 52pt touch target >= 44pt

    private var activePoints: [ToneCurvePoint] {
        toneCurve.points(for: activeChannel)
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(VeyoTheme.canvas)

                // Histogram + Grid + Spline Curves
                Canvas { context, canvasSize in
                    drawGrid(in: &context, size: canvasSize)
                    drawHistogram(in: &context, size: canvasSize)
                    drawDiagonal(in: &context, size: canvasSize)

                    for ch in ToneCurveChannel.allCases where ch != activeChannel {
                        if toneCurve.isChannelModified(ch) {
                            drawCurve(points: toneCurve.points(for: ch), color: strokeColor(ch).opacity(0.32), lineWidth: 1.4, in: &context, size: canvasSize)
                        }
                    }

                    drawCurve(points: activePoints, color: strokeColor(activeChannel), lineWidth: 2.2, in: &context, size: canvasSize)
                    drawControlPoints(points: activePoints, color: strokeColor(activeChannel), in: &context, size: canvasSize)
                }

                if let coordText = draggingCoordText {
                    Text(coordText)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(VeyoTheme.onActivePill)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(VeyoTheme.activePill, in: Capsule())
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in
                handleDoubleTap(at: location, size: size)
            }
            .onTapGesture(count: 1) { location in
                handleSingleTap(at: location, size: size)
            }
            .highPriorityGesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        handleDragChanged(value: value, size: size)
                    }
                    .onEnded { _ in
                        draggingPointID = nil
                        draggingCoordText = nil
                        onCommit()
                    }
            )
        }
    }

    // MARK: - Gesture Handlers

    private func handleSingleTap(at location: CGPoint, size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        if nearestPointIndex(to: location, size: size) != nil { return }
        guard activePoints.count < 14 else { return }

        let nx = min(max(Double(location.x / size.width), 0.0), 1.0)
        let ny = min(max(1.0 - Double(location.y / size.height), 0.0), 1.0)
        var updated = activePoints
        updated.append(ToneCurvePoint(x: nx, y: ny))
        onChangePoints(updated)
        onCommit()
    }

    private func handleDoubleTap(at location: CGPoint, size: CGSize) {
        guard let idx = nearestPointIndex(to: location, size: size) else { return }
        var updated = activePoints
        if idx == 0 {
            updated[0].x = 0.0
            updated[0].y = 0.0
        } else if idx == updated.count - 1 {
            updated[updated.count - 1].x = 1.0
            updated[updated.count - 1].y = 1.0
        } else {
            updated.remove(at: idx)
        }
        onChangePoints(updated)
        onCommit()
    }

    private func handleDragChanged(value: DragGesture.Value, size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }

        if draggingPointID == nil {
            if let existingIdx = nearestPointIndex(to: value.startLocation, size: size) {
                draggingPointID = activePoints[existingIdx].id
            } else if activePoints.count < 14 {
                let startX = min(max(Double(value.startLocation.x / size.width), 0.02), 0.98)
                let startY = min(max(1.0 - Double(value.startLocation.y / size.height), 0.0), 1.0)
                let inserted = ToneCurvePoint(x: startX, y: startY)
                var updated = activePoints
                updated.append(inserted)
                draggingPointID = inserted.id
                onChangePoints(updated)
            }
        }

        guard let targetID = draggingPointID,
              let idx = activePoints.firstIndex(where: { $0.id == targetID }) else {
            return
        }

        var nx = min(max(Double(value.location.x / size.width), 0.0), 1.0)
        let ny = min(max(1.0 - Double(value.location.y / size.height), 0.0), 1.0)

        var updated = activePoints
        let minSep = 0.02
        if idx == 0 {
            let maxBound = updated.count > 1 ? max(0.0, updated[1].x - minSep) : 0.98
            nx = min(max(nx, 0.0), maxBound)
        } else if idx == updated.count - 1 {
            let minBound = updated.count > 1 ? min(1.0, updated[updated.count - 2].x + minSep) : 0.02
            nx = min(max(nx, minBound), 1.0)
        } else {
            let lo = updated[idx - 1].x + minSep
            let hi = updated[idx + 1].x - minSep
            nx = min(max(nx, lo), max(lo, hi))
        }

        updated[idx].x = nx
        updated[idx].y = ny
        let inVal = Int((nx * 255.0).rounded())
        let outVal = Int((ny * 255.0).rounded())
        draggingCoordText = "输入 \(inVal) → 输出 \(outVal)"
        onChangePoints(updated)
    }

    private func nearestPointIndex(to location: CGPoint, size: CGSize) -> Int? {
        var bestIdx: Int?
        var bestDist = hitRadius
        for (idx, pt) in activePoints.enumerated() {
            let px = CGFloat(pt.x) * size.width
            let py = CGFloat(1.0 - pt.y) * size.height
            let dist = hypot(location.x - px, location.y - py)
            if dist <= bestDist {
                bestDist = dist
                bestIdx = idx
            }
        }
        return bestIdx
    }

    // MARK: - Canvas Drawing

    private func drawGrid(in context: inout GraphicsContext, size: CGSize) {
        var path = Path()
        for step in 1...3 {
            let frac = CGFloat(step) / 4.0
            let x = size.width * frac
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: size.height))

            let y = size.height * frac
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
        }
        context.stroke(path, with: .color(VeyoTheme.border), lineWidth: 0.75)
    }

    private func drawDiagonal(in context: inout GraphicsContext, size: CGSize) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        path.addLine(to: CGPoint(x: size.width, y: 0))
        context.stroke(path, with: .color(VeyoTheme.textMuted), style: StrokeStyle(lineWidth: 0.9, dash: [4, 4]))
    }

    private func drawHistogram(in context: inout GraphicsContext, size: CGSize) {
        guard histogram.count >= 4 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        let count = histogram.count
        for i in 0..<count {
            let x = (CGFloat(i) / CGFloat(count - 1)) * size.width
            let h = CGFloat(histogram[i]) * size.height * 0.78
            path.addLine(to: CGPoint(x: x, y: size.height - h))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        context.fill(path, with: .color(VeyoTheme.textSecondary.opacity(0.14)))
    }

    private func drawCurve(points: [ToneCurvePoint], color: Color, lineWidth: CGFloat, in context: inout GraphicsContext, size: CGSize) {
        let samples = 64
        var path = Path()
        for i in 0...samples {
            let x = Double(i) / Double(samples)
            let y = MonotoneCubicSpline.evaluate(x: x, points: points)
            let pt = CGPoint(x: CGFloat(x) * size.width, y: CGFloat(1.0 - y) * size.height)
            if i == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        context.stroke(path, with: .color(color), lineWidth: lineWidth)
    }

    private func drawControlPoints(points: [ToneCurvePoint], color: Color, in context: inout GraphicsContext, size: CGSize) {
        for pt in points {
            let center = CGPoint(x: CGFloat(pt.x) * size.width, y: CGFloat(1.0 - pt.y) * size.height)
            let isDragging = pt.id == draggingPointID
            let r: CGFloat = isDragging ? 6.5 : 5.0
            let circle = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
            context.fill(circle, with: .color(isDragging ? color : VeyoTheme.canvas))
            context.stroke(circle, with: .color(color), lineWidth: 2.0)
        }
    }

    private func strokeColor(_ channel: ToneCurveChannel) -> Color {
        switch channel {
        case .rgb: return VeyoTheme.textPrimary
        case .red: return Color(red: 0.96, green: 0.30, blue: 0.28)
        case .green: return Color(red: 0.30, green: 0.86, blue: 0.44)
        case .blue: return Color(red: 0.32, green: 0.60, blue: 0.98)
        }
    }
}

// MARK: - Color Mixer Panel (`混色器` = 8-Color HSL + Point Color)

struct PhotoColorMixerPanelView: View {
    private enum MixerSubMode: String, CaseIterable, Identifiable {
        case hsl
        case pointColor

        var id: String { rawValue }
        var title: String {
            switch self {
            case .hsl: return "混色器"
            case .pointColor: return "点颜色"
            }
        }
    }

    @Binding var colorMixer: PhotoColorMixerSettings
    @Binding var pointColor: PhotoPointColorSettings
    @Binding var selectedHSLBand: HSLColorBand
    @Binding var selectedPointColorID: UUID?
    let isSamplingPointColor: Bool
    let isVisualizingPointColorRange: Bool
    let onToggleSamplingPointColor: (Bool) -> Void
    let onToggleVisualizeRange: () -> Void
    let onSelectPointColorSwatch: (UUID) -> Void
    let onDeletePointColorSwatch: (UUID) -> Void
    let onResetPointColor: () -> Void
    let onCommit: () -> Void

    @State private var subMode: MixerSubMode = .hsl
    @Namespace private var mixerSubModeNamespace

    private var selectedSwatch: PhotoPointColorSwatch? {
        guard let selectedPointColorID else { return nil }
        return pointColor.swatches.first { $0.id == selectedPointColorID }
    }

    var body: some View {
        VStack(spacing: 10) {
            // Top bar: 混色器 | 点颜色 + Eye bypass + Reset
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(MixerSubMode.allCases) { mode in
                        let selected = subMode == mode
                        Button {
                            withAnimation(.developPanelSpring) {
                                subMode = mode
                            }
                            if mode != .pointColor {
                                if isSamplingPointColor {
                                    onToggleSamplingPointColor(false)
                                }
                                if isVisualizingPointColorRange {
                                    onToggleVisualizeRange()
                                }
                            }
                        } label: {
                            Text(mode.title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(selected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background {
                                    if selected {
                                        Capsule()
                                            .fill(VeyoTheme.activePill)
                                            .matchedGeometryEffect(id: "mixerSubModePill", in: mixerSubModeNamespace)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.controlSurface, in: Capsule())

                Spacer()

                if subMode == .hsl {
                    let mixer = colorMixer
                    Button {
                        var updated = colorMixer
                        updated.isEnabled.toggle()
                        colorMixer = updated
                        onCommit()
                    } label: {
                        Image(systemName: mixer.isEnabled ? "eye.fill" : "eye.slash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(mixer.isEnabled ? VeyoTheme.accent : VeyoTheme.textMuted)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("混色器旁路开关")

                    Button {
                        var updated = colorMixer
                        if updated.hasAdjustment(for: selectedHSLBand) {
                            updated.reset(band: selectedHSLBand)
                        } else {
                            updated.resetAll()
                        }
                        colorMixer = updated
                        onCommit()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(!mixer.isDefault ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(mixer.isDefault)
                    .accessibilityLabel("重置混色器")
                } else {
                    let point = pointColor
                    Button {
                        var updated = pointColor
                        updated.isEnabled.toggle()
                        pointColor = updated
                        onCommit()
                    } label: {
                        Image(systemName: point.isEnabled ? "eye.fill" : "eye.slash")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(point.isEnabled ? VeyoTheme.accent : VeyoTheme.textMuted)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("点颜色旁路开关")

                    Button {
                        onResetPointColor()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(!point.swatches.isEmpty ? VeyoTheme.textPrimary : VeyoTheme.textMuted)
                            .frame(width: 28, height: 28)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(point.swatches.isEmpty)
                    .accessibilityLabel("重置点颜色")
                }
            }

            if subMode == .hsl {
                hslContent
                    .transition(.opacity)
            } else {
                pointColorContent
                    .transition(.opacity)
            }
        }
    }

    // MARK: - 8-Color HSL

    private var hslContent: some View {
        let band = selectedHSLBand
        let adj = colorMixer[band]
        let swatch = Color(red: band.swatchRGB.r, green: band.swatchRGB.g, blue: band.swatchRGB.b)

        return VStack(spacing: 10) {
            // 8 color dots in one single row
            HStack(spacing: 6) {
                ForEach(HSLColorBand.allCases) { b in
                    let isSelected = b == band
                    let isModified = colorMixer.hasAdjustment(for: b)
                    let dotColor = Color(red: b.swatchRGB.r, green: b.swatchRGB.g, blue: b.swatchRGB.b)
                    Button {
                        selectedHSLBand = b
                    } label: {
                        VStack(spacing: 3) {
                            Circle()
                                .fill(dotColor)
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Circle()
                                        .stroke(isSelected ? VeyoTheme.textPrimary : VeyoTheme.border, lineWidth: isSelected ? 2.5 : 1)
                                )
                            Circle()
                                .fill(isModified ? VeyoTheme.accent : Color.clear)
                                .frame(width: 4, height: 4)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(b.title)
                }
            }

            VStack(spacing: 8) {
                GradientSliderRow(
                    title: "色相",
                    value: Binding(
                        get: { colorMixer[selectedHSLBand].hue },
                        set: { newVal in
                            var updated = colorMixer
                            var current = updated[selectedHSLBand]
                            current.hue = min(max(newVal, -100), 100)
                            updated[selectedHSLBand] = current
                            colorMixer = updated
                        }
                    ),
                    range: -100...100,
                    gradient: hueGradient(around: band),
                    onCommit: onCommit
                )

                GradientSliderRow(
                    title: "饱和度",
                    value: Binding(
                        get: { colorMixer[selectedHSLBand].saturation },
                        set: { newVal in
                            var updated = colorMixer
                            var current = updated[selectedHSLBand]
                            current.saturation = min(max(newVal, -100), 100)
                            updated[selectedHSLBand] = current
                            colorMixer = updated
                        }
                    ),
                    range: -100...100,
                    gradient: [Color(white: 0.35), swatch],
                    onCommit: onCommit
                )

                GradientSliderRow(
                    title: "明亮度",
                    value: Binding(
                        get: { colorMixer[selectedHSLBand].luminance },
                        set: { newVal in
                            var updated = colorMixer
                            var current = updated[selectedHSLBand]
                            current.luminance = min(max(newVal, -100), 100)
                            updated[selectedHSLBand] = current
                            colorMixer = updated
                        }
                    ),
                    range: -100...100,
                    gradient: [Color(white: 0.08), swatch, Color(white: 0.94)],
                    onCommit: onCommit
                )
            }
            .opacity(colorMixer.isEnabled ? 1.0 : 0.45)

            Text("\(band.title)通道已修改")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(VeyoTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .frame(height: 14)
                .opacity(adj.isDefault ? 0.0 : 1.0)
        }
    }

    private func hueGradient(around band: HSLColorBand) -> [Color] {
        let c = band.hueCenterDegrees
        return [-36.0, 0.0, 36.0].map { delta in
            let hsl = PhotoHSLColor(h: c + delta, s: 0.85, l: 0.55)
            let rgb = hsl.toRGB()
            return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
        }
    }

    // MARK: - Point Color

    private var pointColorContent: some View {
        let swatches = pointColor.swatches

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    onToggleSamplingPointColor(!isSamplingPointColor)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "eyedropper.halffull")
                        Text(isSamplingPointColor ? "取色中..." : "吸管")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSamplingPointColor ? VeyoTheme.onAccent : VeyoTheme.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(isSamplingPointColor ? VeyoTheme.accent : VeyoTheme.controlSurface, in: Capsule())
                }
                .buttonStyle(.plain)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(swatches) { swatch in
                            let rgb = swatch.sampledColorHSL.toRGB()
                            let color = Color(red: rgb.r, green: rgb.g, blue: rgb.b)
                            let selected = swatch.id == selectedPointColorID
                            ZStack(alignment: .topTrailing) {
                                Button {
                                    onSelectPointColorSwatch(swatch.id)
                                } label: {
                                    Circle()
                                        .fill(color)
                                        .frame(width: 28, height: 28)
                                        .overlay(
                                            Circle()
                                                .stroke(selected ? VeyoTheme.textPrimary : VeyoTheme.border, lineWidth: selected ? 2.5 : 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        onDeletePointColorSwatch(swatch.id)
                                    } label: {
                                        Label("删除样本", systemImage: "trash")
                                    }
                                }

                                if selected {
                                    Button {
                                        onDeletePointColorSwatch(swatch.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 7, weight: .bold))
                                            .foregroundStyle(VeyoTheme.textPrimary)
                                            .frame(width: 13, height: 13)
                                            .background(VeyoTheme.canvas.opacity(0.9), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 3, y: -3)
                                }
                            }
                            .padding(.top, 4)
                            .padding(.trailing, 4)
                        }
                    }
                }
            }

            if let swatch = selectedSwatch {
                let rgb = swatch.sampledColorHSL.toRGB()
                let baseColor = Color(red: rgb.r, green: rgb.g, blue: rgb.b)

                VStack(spacing: 7) {
                    GradientSliderRow(
                        title: "色相偏移",
                        value: Binding(
                            get: { selectedSwatch?.hueShift ?? 0 },
                            set: { newVal in
                                guard let idx = pointColor.swatches.firstIndex(where: { $0.id == selectedPointColorID }) else { return }
                                var updated = pointColor
                                updated.swatches[idx].hueShift = min(max(newVal, -100), 100)
                                pointColor = updated
                            }
                        ),
                        range: -100...100,
                        gradient: [
                            swatchShiftedColor(hsl: swatch.sampledColorHSL, deltaH: -35),
                            baseColor,
                            swatchShiftedColor(hsl: swatch.sampledColorHSL, deltaH: 35)
                        ],
                        onCommit: onCommit
                    )

                    GradientSliderRow(
                        title: "饱和度偏移",
                        value: Binding(
                            get: { selectedSwatch?.saturationShift ?? 0 },
                            set: { newVal in
                                guard let idx = pointColor.swatches.firstIndex(where: { $0.id == selectedPointColorID }) else { return }
                                var updated = pointColor
                                updated.swatches[idx].saturationShift = min(max(newVal, -100), 100)
                                pointColor = updated
                            }
                        ),
                        range: -100...100,
                        gradient: [Color(white: 0.35), baseColor],
                        onCommit: onCommit
                    )

                    GradientSliderRow(
                        title: "明亮度偏移",
                        value: Binding(
                            get: { selectedSwatch?.luminanceShift ?? 0 },
                            set: { newVal in
                                guard let idx = pointColor.swatches.firstIndex(where: { $0.id == selectedPointColorID }) else { return }
                                var updated = pointColor
                                updated.swatches[idx].luminanceShift = min(max(newVal, -100), 100)
                                pointColor = updated
                            }
                        ),
                        range: -100...100,
                        gradient: [Color(white: 0.08), baseColor, Color(white: 0.94)],
                        onCommit: onCommit
                    )

                    GradientSliderRow(
                        title: "范围",
                        value: Binding(
                            get: { selectedSwatch?.range ?? 50 },
                            set: { newVal in
                                guard let idx = pointColor.swatches.firstIndex(where: { $0.id == selectedPointColorID }) else { return }
                                var updated = pointColor
                                updated.swatches[idx].range = min(max(newVal, 0), 100)
                                pointColor = updated
                            }
                        ),
                        range: 0...100,
                        gradient: [VeyoTheme.controlSurface, VeyoTheme.accent],
                        onCommit: onCommit
                    )

                    HStack {
                        Spacer()
                        Button {
                            onToggleVisualizeRange()
                        } label: {
                            Label("可视化范围", systemImage: isVisualizingPointColorRange ? "eye.fill" : "viewfinder")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(isVisualizingPointColorRange ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(
                                    isVisualizingPointColorRange ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .opacity(pointColor.isEnabled ? 1.0 : 0.45)
            } else {
                Text("点击左侧吸管，然后在上方画面按住拖动取色（最多 8 个）")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    private func swatchShiftedColor(hsl: PhotoHSLColor, deltaH: Double) -> Color {
        let shifted = PhotoHSLColor(h: hsl.h + deltaH, s: max(hsl.s, 0.4), l: hsl.l)
        let rgb = shifted.toRGB()
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

private struct GradientSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let gradient: [Color]
    let onCommit: () -> Void

    @State private var isDragging = false

    private let thumbSize: CGFloat = 16
    private let activeThumbSize: CGFloat = 18

    private var span: Double {
        max(1e-9, range.upperBound - range.lowerBound)
    }

    private var isBipolar: Bool {
        range.lowerBound < 0 && range.upperBound > 0
    }

    private var valueFraction: CGFloat {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return CGFloat((clamped - range.lowerBound) / span)
    }

    private var originFraction: CGFloat {
        CGFloat((0 - range.lowerBound) / span)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)
                .frame(width: 58, alignment: .leading)

            GeometryReader { proxy in
                let inset = thumbSize * 0.5
                let usableWidth = max(1, proxy.size.width - inset * 2)
                let midY = proxy.size.height * 0.5
                let thumbX = inset + valueFraction * usableWidth
                let currentThumbDiameter = isDragging ? activeThumbSize : thumbSize

                ZStack(alignment: .leading) {
                    LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing)
                        .frame(width: usableWidth, height: 4)
                        .clipShape(Capsule())
                        .opacity(0.92)
                        .position(x: proxy.size.width * 0.5, y: midY)

                    if isBipolar {
                        Rectangle()
                            .fill(VeyoTheme.textMuted)
                            .frame(width: 1.5, height: 9)
                            .position(x: inset + originFraction * usableWidth, y: midY)
                    }

                    Circle()
                        .fill(VeyoTheme.textPrimary)
                        .frame(width: currentThumbDiameter, height: currentThumbDiameter)
                        .overlay(
                            Circle()
                                .stroke(VeyoTheme.canvas, lineWidth: 1.5)
                        )
                        .position(x: thumbX, y: midY)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .highPriorityGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            if !isDragging {
                                isDragging = true
                            }
                            let rawFrac = (drag.location.x - inset) / usableWidth
                            let clampedFrac = min(max(Double(rawFrac), 0.0), 1.0)
                            let snapped = (range.lowerBound + clampedFrac * span).rounded()
                            value = min(max(snapped, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in
                            isDragging = false
                            onCommit()
                        }
                )
            }
            .frame(height: 28)
            .accessibilityRepresentation {
                Slider(value: $value, in: range)
            }

            Text(formattedValue)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(abs(value) > 0.5 && range.lowerBound < 0 ? VeyoTheme.accent : VeyoTheme.textSecondary)
                .frame(width: 34, alignment: .trailing)
        }
        .frame(height: 28)
    }

    private var formattedValue: String {
        let rounded = Int(value.rounded())
        if range.lowerBound < 0 && rounded > 0 {
            return "+\(rounded)"
        }
        return "\(rounded)"
    }
}

// MARK: - Interactive Loupe Eyedropper Overlay

struct PointColorLoupeOverlay: View {
    let previewImage: UIImage
    let imageRect: CGRect
    let containerSize: CGSize
    let onSampled: (PhotoHSLColor) -> Void

    @State private var touchPoint: CGPoint?
    @State private var sampledRGB: (r: Double, g: Double, b: Double) = (0.5, 0.5, 0.5)
    @State private var sampledHSL: PhotoHSLColor?
    @State private var loupePatch: UIImage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())

            if let touch = touchPoint {
                let loupePos = clampedLoupePosition(for: touch)
                let ringColor = Color(red: sampledRGB.r, green: sampledRGB.g, blue: sampledRGB.b)

                ZStack {
                    if let loupePatch {
                        Image(uiImage: loupePatch)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFill()
                    } else {
                        ringColor
                    }

                    // Center crosshair
                    Path { p in
                        p.move(to: CGPoint(x: 36, y: 26))
                        p.addLine(to: CGPoint(x: 36, y: 46))
                        p.move(to: CGPoint(x: 26, y: 36))
                        p.addLine(to: CGPoint(x: 46, y: 36))
                    }
                    .stroke(Color.white.opacity(0.9), lineWidth: 1.2)
                    .shadow(color: .black.opacity(0.6), radius: 1)
                }
                .frame(width: 72, height: 72)
                .clipShape(Circle())
                .overlay(Circle().stroke(ringColor, lineWidth: 5))
                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                .shadow(color: .black.opacity(0.55), radius: 8, y: 3)
                .position(loupePos)
                .allowsHitTesting(false)
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .highPriorityGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    updateSample(at: value.location)
                }
                .onEnded { _ in
                    if let sampledHSL {
                        onSampled(sampledHSL)
                    }
                    touchPoint = nil
                    loupePatch = nil
                }
        )
    }

    private func clampedLoupePosition(for touch: CGPoint) -> CGPoint {
        let x = min(max(touch.x, 44), max(44, containerSize.width - 44))
        let preferredY = touch.y - 70
        let y = preferredY >= 44 ? preferredY : min(containerSize.height - 44, touch.y + 70)
        return CGPoint(x: x, y: y)
    }

    private func updateSample(at location: CGPoint) {
        guard imageRect.width > 1, imageRect.height > 1,
              let cgImage = previewImage.cgImage else { return }

        let clampedX = min(max(location.x, imageRect.minX), imageRect.maxX)
        let clampedY = min(max(location.y, imageRect.minY), imageRect.maxY)
        touchPoint = CGPoint(x: clampedX, y: clampedY)

        let nx = Double((clampedX - imageRect.minX) / imageRect.width)
        let ny = Double((clampedY - imageRect.minY) / imageRect.height)

        let px = min(max(Int((nx * Double(cgImage.width)).rounded()), 0), max(0, cgImage.width - 1))
        let py = min(max(Int((ny * Double(cgImage.height)).rounded()), 0), max(0, cgImage.height - 1))

        // 1. Sample 5x5 average RGB into a 1x1 sRGB/DisplayP3 context
        let sampleRect = CGRect(
            x: max(0, px - 2),
            y: max(0, py - 2),
            width: min(5, cgImage.width - max(0, px - 2)),
            height: min(5, cgImage.height - max(0, py - 2))
        )
        if let patch5 = cgImage.cropping(to: sampleRect) {
            var pixel = [UInt8](repeating: 0, count: 4)
            let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(patch5, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                let r = Double(pixel[0]) / 255.0
                let g = Double(pixel[1]) / 255.0
                let b = Double(pixel[2]) / 255.0
                sampledRGB = (r, g, b)
                sampledHSL = PhotoHSLColor(r: r, g: g, b: b)
            }
        }

        // 2. Crop 24x24 patch around pixel for 3x magnified circular loupe
        let zoomHalf = 12
        let zoomX = max(0, min(cgImage.width - zoomHalf * 2, px - zoomHalf))
        let zoomY = max(0, min(cgImage.height - zoomHalf * 2, py - zoomHalf))
        let zoomRect = CGRect(
            x: zoomX,
            y: zoomY,
            width: min(zoomHalf * 2, cgImage.width),
            height: min(zoomHalf * 2, cgImage.height)
        )
        if let patch = cgImage.cropping(to: zoomRect) {
            loupePatch = UIImage(cgImage: patch)
        }
    }
}

// MARK: - Touch White Balance Eyedropper Overlay (Draggable Crosshair + Offset Loupe)

struct WhiteBalanceLoupeOverlay: View {
    let previewImage: UIImage
    let imageRect: CGRect
    let containerSize: CGSize
    let boundaryWarning: PhotoWhiteBalanceBoundaryWarning?
    let onSampleDebounced: (CGPoint) -> Void
    let onSampleEnded: (CGPoint) -> Void

    @State private var normalizedPoint: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @State private var dragStartNormalizedPoint: CGPoint? = nil
    @State private var isDragging: Bool = false
    @State private var sampledRGB: (r: Double, g: Double, b: Double) = (0.5, 0.5, 0.5)
    @State private var loupePatch: UIImage?
    @State private var debounceTask: Task<Void, Never>?

    private var targetPosition: CGPoint {
        CGPoint(
            x: imageRect.minX + normalizedPoint.x * imageRect.width,
            y: imageRect.minY + normalizedPoint.y * imageRect.height
        )
    }

    var body: some View {
        let target = targetPosition
        let ringColor = Color(red: sampledRGB.r, green: sampledRGB.g, blue: sampledRGB.b)
        let isWarning = boundaryWarning != nil

        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())

            // Persistent draggable crosshair reticle on the photo
            ZStack {
                Circle()
                    .stroke(isWarning ? VeyoTheme.warningAmber : Color.white, lineWidth: isDragging ? 2.0 : 1.8)
                    .frame(width: 28, height: 28)
                    .shadow(color: .black.opacity(0.65), radius: 2)

                Circle()
                    .fill(ringColor)
                    .frame(width: 7, height: 7)
                    .overlay(Circle().stroke(Color.white, lineWidth: 1))

                Path { p in
                    p.move(to: CGPoint(x: 18, y: 2))
                    p.addLine(to: CGPoint(x: 18, y: 11))
                    p.move(to: CGPoint(x: 18, y: 25))
                    p.addLine(to: CGPoint(x: 18, y: 34))
                    p.move(to: CGPoint(x: 2, y: 18))
                    p.addLine(to: CGPoint(x: 11, y: 18))
                    p.move(to: CGPoint(x: 25, y: 18))
                    p.addLine(to: CGPoint(x: 34, y: 18))
                }
                .stroke(isWarning ? VeyoTheme.warningAmber : Color.white.opacity(0.95), lineWidth: 1.4)
                .frame(width: 36, height: 36)
                .shadow(color: .black.opacity(0.7), radius: 1.5)
            }
            .position(target)
            .allowsHitTesting(false)

            // Elevated 3x circular magnifier loupe + RGB readout while dragging
            if isDragging {
                let loupePos = clampedLoupePosition(for: target)
                let rInt = Int((sampledRGB.r * 255.0).rounded())
                let gInt = Int((sampledRGB.g * 255.0).rounded())
                let bInt = Int((sampledRGB.b * 255.0).rounded())

                VStack(spacing: 5) {
                    ZStack {
                        if let loupePatch {
                            Image(uiImage: loupePatch)
                                .resizable()
                                .interpolation(.none)
                                .scaledToFill()
                        } else {
                            ringColor
                        }

                        Path { p in
                            p.move(to: CGPoint(x: 38, y: 27))
                            p.addLine(to: CGPoint(x: 38, y: 49))
                            p.move(to: CGPoint(x: 27, y: 38))
                            p.addLine(to: CGPoint(x: 49, y: 38))
                        }
                        .stroke(Color.white.opacity(0.92), lineWidth: 1.2)
                        .shadow(color: .black.opacity(0.65), radius: 1)
                    }
                    .frame(width: 76, height: 76)
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .stroke(isWarning ? VeyoTheme.warningAmber : ringColor, lineWidth: 5)
                    )
                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                    .shadow(color: .black.opacity(0.55), radius: 8, y: 3)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(ringColor)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 0.8))
                        Text("R \(rInt) · G \(gInt) · B \(bInt)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(isWarning ? VeyoTheme.warningAmber : VeyoTheme.textPrimary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(VeyoTheme.surface.opacity(0.92), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(isWarning ? VeyoTheme.warningAmber.opacity(0.8) : VeyoTheme.border, lineWidth: 1)
                    )
                }
                .position(loupePos)
                .allowsHitTesting(false)
            }
        }
        .frame(width: containerSize.width, height: containerSize.height)
        .onAppear {
            updateLoupePatch(for: normalizedPoint)
        }
        .onDisappear {
            debounceTask?.cancel()
            debounceTask = nil
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    let startNorm = dragStartNormalizedPoint ?? normalizedPoint
                    if dragStartNormalizedPoint == nil {
                        dragStartNormalizedPoint = startNorm
                    }
                    isDragging = true
                    let nextNorm = shiftedNormalizedPoint(from: startNorm, translation: value.translation)
                    normalizedPoint = nextNorm
                    updateLoupePatch(for: nextNorm)
                    scheduleDebouncedSolve(for: nextNorm)
                }
                .onEnded { value in
                    debounceTask?.cancel()
                    debounceTask = nil
                    let startNorm = dragStartNormalizedPoint ?? normalizedPoint
                    dragStartNormalizedPoint = nil
                    let finalNorm = shiftedNormalizedPoint(from: startNorm, translation: value.translation)
                    normalizedPoint = finalNorm
                    updateLoupePatch(for: finalNorm)
                    isDragging = false
                    onSampleEnded(finalNorm)
                }
        )
    }

    private func shiftedNormalizedPoint(from startNorm: CGPoint, translation: CGSize) -> CGPoint {
        guard imageRect.width > 1, imageRect.height > 1 else {
            return startNorm
        }
        let nextX = startNorm.x + translation.width / imageRect.width
        let nextY = startNorm.y + translation.height / imageRect.height
        return CGPoint(
            x: min(max(nextX, 0), 1),
            y: min(max(nextY, 0), 1)
        )
    }

    private func clampedLoupePosition(for target: CGPoint) -> CGPoint {
        let halfW: CGFloat = 68
        let x = min(max(target.x, halfW), max(halfW, containerSize.width - halfW))
        let preferredY = target.y - 84
        let y = preferredY >= 58 ? preferredY : min(containerSize.height - 58, target.y + 84)
        return CGPoint(x: x, y: y)
    }

    private func scheduleDebouncedSolve(for point: CGPoint) {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            onSampleDebounced(point)
        }
    }

    private func updateLoupePatch(for norm: CGPoint) {
        guard let cgImage = previewImage.cgImage,
              cgImage.width > 0,
              cgImage.height > 0 else { return }

        let px = min(max(Int((Double(norm.x) * Double(cgImage.width)).rounded()), 0), cgImage.width - 1)
        let py = min(max(Int((Double(norm.y) * Double(cgImage.height)).rounded()), 0), cgImage.height - 1)

        // 1. Sample 5x5 average RGB in Display P3 for live ring + RGB readout
        let left = max(0, px - 2)
        let top = max(0, py - 2)
        let sampleRect = CGRect(
            x: left,
            y: top,
            width: min(5, cgImage.width - left),
            height: min(5, cgImage.height - top)
        )
        if let patch5 = cgImage.cropping(to: sampleRect) {
            var pixel = [UInt8](repeating: 0, count: 4)
            let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: &pixel,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.draw(patch5, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                sampledRGB = (
                    Double(pixel[0]) / 255.0,
                    Double(pixel[1]) / 255.0,
                    Double(pixel[2]) / 255.0
                )
            }
        }

        // 2. Crop 24x24 patch around pixel for 3x magnified circular loupe
        let zoomHalf = 12
        let zoomX = max(0, min(cgImage.width - zoomHalf * 2, px - zoomHalf))
        let zoomY = max(0, min(cgImage.height - zoomHalf * 2, py - zoomHalf))
        let zoomRect = CGRect(
            x: zoomX,
            y: zoomY,
            width: min(zoomHalf * 2, cgImage.width),
            height: min(zoomHalf * 2, cgImage.height)
        )
        if let patch = cgImage.cropping(to: zoomRect) {
            loupePatch = UIImage(cgImage: patch)
        }
    }
}
