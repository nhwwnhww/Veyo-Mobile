import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    init(hex hexString: String, alpha: Double = 1.0) {
        let cleaned = hexString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        if let value = UInt32(cleaned, radix: 16) {
            self.init(hex: value, alpha: alpha)
        } else {
            self.init(hex: 0x0ABAB5, alpha: alpha)
        }
    }
}

/// Centralized palette structure supporting darkroom theme and future light mode expansion.
struct VeyoColorPalette: Sendable {
    let canvas: Color
    let fullscreenCanvas: Color
    let surface: Color
    let controlSurface: Color
    let border: Color

    let accent: Color
    let onAccent: Color
    let activePill: Color
    let onActivePill: Color

    let textPrimary: Color
    let textSecondary: Color
    let textMuted: Color

    let ratingStar: Color
    let warningAmber: Color
    let destructive: Color
    let success: Color
    let maskOverlay: Color

    static let dark = VeyoColorPalette(
        canvas: Color(hex: 0x181B1D),
        fullscreenCanvas: Color(hex: 0x000000),
        surface: Color(hex: 0x24292D),
        controlSurface: Color(hex: 0x32393F),
        border: Color(hex: 0x32393F),
        accent: Color(hex: 0x0ABAB5),
        onAccent: Color(hex: 0x181B1D),
        activePill: Color(hex: 0xD9F2F0),
        onActivePill: Color(hex: 0x181B1D),
        textPrimary: Color(hex: 0xF8FAFA),
        textSecondary: Color(hex: 0xD8DFE2),
        textMuted: Color(hex: 0x4E5D66),
        ratingStar: Color(hex: 0xF5B731),
        warningAmber: Color(hex: 0xE6B85C),
        destructive: Color(hex: 0xE55353),
        success: Color(hex: 0x3BB273),
        maskOverlay: Color(hex: 0xE8437F)
    )

    static let light = VeyoColorPalette(
        canvas: Color(hex: 0xF8FAFA),
        fullscreenCanvas: Color(hex: 0x000000),
        surface: Color(hex: 0xFFFFFF),
        controlSurface: Color(hex: 0xE6ECEF),
        border: Color(hex: 0xD8DFE2),
        accent: Color(hex: 0x0ABAB5),
        onAccent: Color(hex: 0x181B1D),
        activePill: Color(hex: 0xD9F2F0),
        onActivePill: Color(hex: 0x181B1D),
        textPrimary: Color(hex: 0x181B1D),
        textSecondary: Color(hex: 0x4E5D66),
        textMuted: Color(hex: 0x8C9AA3),
        ratingStar: Color(hex: 0xE09F1F),
        warningAmber: Color(hex: 0xC98D26),
        destructive: Color(hex: 0xD64545),
        success: Color(hex: 0x2A9D62),
        maskOverlay: Color(hex: 0xD8346E)
    )
}

private struct VeyoPaletteKey: EnvironmentKey {
    static let defaultValue: VeyoColorPalette = .dark
}

extension EnvironmentValues {
    var veyoPalette: VeyoColorPalette {
        get { self[VeyoPaletteKey.self] }
        set { self[VeyoPaletteKey.self] = newValue }
    }
}

/// VEYO Micro-Cinema Professional Darkroom Design System.
enum VeyoTheme {
    static let palette: VeyoColorPalette = .dark

    static let canvas = palette.canvas
    static let fullscreenCanvas = palette.fullscreenCanvas
    static let surface = palette.surface
    static let controlSurface = palette.controlSurface
    static let border = palette.border

    static let accent = palette.accent
    static let onAccent = palette.onAccent
    static let activePill = palette.activePill
    static let onActivePill = palette.onActivePill

    static let textPrimary = palette.textPrimary
    static let textSecondary = palette.textSecondary
    static let textMuted = palette.textMuted

    static let ratingStar = palette.ratingStar
    static let warningAmber = palette.warningAmber
    static let destructive = palette.destructive
    static let success = palette.success
    static let maskOverlay = palette.maskOverlay
}

/// Precision darkroom slider with slate track (`#32393F`), optional micro-ticks / center zero mark,
/// Tiffany Blue active fill (`#0ABAB5`), and crisp cloud-white thumb (`#F8FAFA`).
struct VeyoPrecisionSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 0
    var showsTicks: Bool = true
    var onEditingChanged: (Bool) -> Void = { _ in }

    @Environment(\.isEnabled) private var isEnabled
    @State private var isDragging = false

    private let thumbSize: CGFloat = 16
    private let activeThumbSize: CGFloat = 18
    private let trackHeight: CGFloat = 3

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
        guard isBipolar else { return 0 }
        return CGFloat((0 - range.lowerBound) / span)
    }

    var body: some View {
        GeometryReader { proxy in
            let inset = thumbSize * 0.5
            let usableWidth = max(1, proxy.size.width - inset * 2)
            let midY = proxy.size.height * 0.5
            let thumbX = inset + valueFraction * usableWidth
            let originX = inset + originFraction * usableWidth
            let fillStartX = min(originX, thumbX)
            let fillWidth = abs(thumbX - originX)
            let currentThumbDiameter = isDragging ? activeThumbSize : thumbSize

            ZStack(alignment: .leading) {
                // Base track
                Capsule()
                    .fill(VeyoTheme.controlSurface)
                    .frame(width: usableWidth, height: trackHeight)
                    .position(x: proxy.size.width * 0.5, y: midY)

                // Minimalist precision ticks
                if showsTicks {
                    tickMarks(inset: inset, usableWidth: usableWidth, midY: midY)
                }

                // Active fill track
                Capsule()
                    .fill(VeyoTheme.accent)
                    .frame(width: max(trackHeight, fillWidth), height: trackHeight)
                    .position(x: fillStartX + max(trackHeight, fillWidth) * 0.5, y: midY)

                // Circular thumb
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
                        guard isEnabled else { return }
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let rawFrac = (drag.location.x - inset) / usableWidth
                        let clampedFrac = min(max(Double(rawFrac), 0.0), 1.0)
                        var next = range.lowerBound + clampedFrac * span
                        if step > 0 {
                            let steps = ((next - range.lowerBound) / step).rounded()
                            next = range.lowerBound + steps * step
                        }
                        next = min(max(next, range.lowerBound), range.upperBound)
                        if abs(next) < 1e-9 && isBipolar {
                            next = 0
                        }
                        value = next
                    }
                    .onEnded { _ in
                        guard isEnabled else { return }
                        if isDragging {
                            isDragging = false
                            onEditingChanged(false)
                        }
                    }
            )
        }
        .frame(height: 30)
        .opacity(isEnabled ? 1.0 : 0.45)
        .accessibilityRepresentation {
            Slider(value: $value, in: range)
        }
    }

    @ViewBuilder
    private func tickMarks(inset: CGFloat, usableWidth: CGFloat, midY: CGFloat) -> some View {
        let fractions: [CGFloat] = isBipolar ? [0.25, 0.5, 0.75] : [0.0, 0.5, 1.0]
        ForEach(Array(fractions.enumerated()), id: \.offset) { _, frac in
            let isCenterZero = isBipolar && abs(frac - originFraction) < 0.02
            Rectangle()
                .fill(VeyoTheme.textMuted.opacity(isCenterZero ? 0.95 : 0.65))
                .frame(width: isCenterZero ? 1.5 : 1, height: isCenterZero ? 10 : 5)
                .position(x: inset + frac * usableWidth, y: midY)
        }
        if isBipolar && abs(originFraction - 0.5) >= 0.02 {
            Rectangle()
                .fill(VeyoTheme.textMuted.opacity(0.95))
                .frame(width: 1.5, height: 10)
                .position(x: inset + originFraction * usableWidth, y: midY)
        }
    }
}
