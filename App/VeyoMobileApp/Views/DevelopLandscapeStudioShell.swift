import SwiftUI
import UIKit
import VeyoMobileCore

/// Shared zero-waste landscape editing shell for both Photo Develop and Video Develop.
/// Layout: [Full-Height Edge-to-Edge Canvas + Floating Glass Top HUD] | [Collapsible Full-Height Inspector] | [48pt Vertical Tool Rail]
/// Keeping portrait and landscape backed by the same `DevelopToolbarItem` descriptors prevents drift across modes.
struct DevelopLandscapeStudioShell<
    CanvasContent: View,
    TopHUDContent: View,
    InspectorHeaderAction: View,
    InspectorBody: View
>: View {
    let containerWidth: CGFloat
    let activeToolID: String
    let activeToolTitle: String
    let toolItems: [DevelopToolbarItem]
    @Binding var isInspectorVisible: Bool
    let onSelectTool: (String) -> Void
    @ViewBuilder let canvas: () -> CanvasContent
    @ViewBuilder let topHUD: () -> TopHUDContent
    @ViewBuilder let inspectorHeaderAction: () -> InspectorHeaderAction
    @ViewBuilder let inspectorBody: () -> InspectorBody

    private let railWidth: CGFloat = 48

    private var inspectorWidth: CGFloat {
        min(316, max(256, containerWidth * 0.34))
    }

    var body: some View {
        HStack(spacing: 6) {
            // Left: Full-Height Canvas with Floating Translucent Top HUD
            ZStack(alignment: .top) {
                canvas()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                topHUD()
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Middle-Right: Full-Height Docked Inspector (Collapsible)
            if isInspectorVisible {
                VStack(spacing: 0) {
                    // Sticky Inspector Header (never collides with tool tabs)
                    HStack(spacing: 8) {
                        Text(activeToolTitle)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)

                        Spacer(minLength: 4)

                        inspectorHeaderAction()

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.developPanelSpring) {
                                isInspectorVisible = false
                            }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(VeyoTheme.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(VeyoTheme.controlSurface, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("收起面板")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)

                    Rectangle()
                        .fill(VeyoTheme.border.opacity(0.65))
                        .frame(height: 0.75)

                    ScrollView(.vertical, showsIndicators: false) {
                        inspectorBody()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: inspectorWidth)
                .frame(maxHeight: .infinity)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // Far-Right: Full-Height Vertical Tool Rail (Zero Horizontal Clipping)
            DevelopLandscapeToolRail(
                items: toolItems,
                activeID: isInspectorVisible ? activeToolID : nil,
                onSelect: { id in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    if isInspectorVisible && id == activeToolID {
                        withAnimation(.developPanelSpring) {
                            isInspectorVisible = false
                        }
                    } else {
                        onSelectTool(id)
                        if !isInspectorVisible {
                            withAnimation(.developPanelSpring) {
                                isInspectorVisible = true
                            }
                        }
                    }
                }
            )
            .frame(width: railWidth)
            .frame(maxHeight: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .animation(.developPanelSpring, value: isInspectorVisible)
    }
}

/// Vertical icon + tiny label tool rail docked on the far right in landscape Develop.
struct DevelopLandscapeToolRail: View {
    let items: [DevelopToolbarItem]
    let activeID: String?
    let onSelect: (String) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
                ForEach(items) { item in
                    let isSelected = activeID == item.id
                    Button {
                        onSelect(item.id)
                    } label: {
                        VStack(spacing: 2) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: item.icon)
                                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                                    .frame(width: 24, height: 18)

                                if item.isModified {
                                    Circle()
                                        .fill(isSelected ? VeyoTheme.onActivePill : VeyoTheme.accent)
                                        .frame(width: 4.5, height: 4.5)
                                        .offset(x: 2, y: -1)
                                }
                            }

                            Text(item.title)
                                .font(.system(size: 9.5, weight: isSelected ? .bold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(
                            item.isDisabled
                                ? VeyoTheme.textMuted
                                : (isSelected ? VeyoTheme.onActivePill : (item.iconTint ?? VeyoTheme.textSecondary))
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? VeyoTheme.activePill : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(item.isDisabled)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
        }
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}

/// Compact stacked parameter slider row for landscape right-side inspector.
/// Eliminates the portrait "tap chip -> drag 1 shared slider" extra tap loop.
struct DevelopCompactSliderRow: View {
    let title: String
    let systemImage: String
    let formattedValue: String
    let isModified: Bool
    let value: Binding<Double>
    let range: ClosedRange<Double>
    let step: Double
    var isEnabled: Bool = true
    var onEditingChanged: ((Bool) -> Void)? = nil
    let onReset: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isModified ? VeyoTheme.accent : VeyoTheme.textSecondary)
                    .frame(width: 14)

                Text(title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isModified ? VeyoTheme.textPrimary : VeyoTheme.textSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(formattedValue)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isModified ? VeyoTheme.accent : VeyoTheme.textMuted)

                if isModified {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onReset()
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .frame(width: 18, height: 18)
                            .background(VeyoTheme.controlSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                guard isEnabled, isModified else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onReset()
            }

            VeyoPrecisionSlider(
                value: value,
                range: range,
                step: step,
                showsTicks: false,
                onEditingChanged: onEditingChanged ?? { _ in }
            )
            .disabled(!isEnabled)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(VeyoTheme.canvas.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isModified ? VeyoTheme.accent.opacity(0.32) : VeyoTheme.border.opacity(0.55), lineWidth: 0.75)
        )
    }
}

/// Compact translucent glass section switcher for landscape HUDs (Media Bin / Develop / Workspace / Export).
struct DevelopLandscapeTabSwitcher: View {
    let activeTab: WorkspaceTab
    let availableTabs: [WorkspaceTab]
    let onSelect: (WorkspaceTab) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(availableTabs) { tab in
                let isSelected = tab == activeTab
                Button {
                    guard !isSelected else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onSelect(tab)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: tab.landscapeSymbol)
                            .font(.system(size: 11, weight: .semibold))
                        if isSelected {
                            Text(tab.landscapeShortTitle)
                                .font(.system(size: 10.5, weight: .bold))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textPrimary.opacity(0.85))
                    .padding(.horizontal, isSelected ? 8 : 7)
                    .frame(height: 24)
                    .background(
                        isSelected ? VeyoTheme.activePill : Color.clear,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.displayName)
            }
        }
        .padding(3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
    }
}

/// Compact prev/next stepper + position indicator for landscape Develop HUDs.
struct DevelopLandscapeMediaStepper: View {
    let positionText: String
    let badgeText: String?
    let hasPrevious: Bool
    let hasNext: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onPrevious()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(hasPrevious ? VeyoTheme.textPrimary : VeyoTheme.textMuted.opacity(0.45))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasPrevious)
            .accessibilityLabel("上一项")

            Text(positionText)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(VeyoTheme.textPrimary)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onNext()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(hasNext ? VeyoTheme.textPrimary : VeyoTheme.textMuted.opacity(0.45))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasNext)
            .accessibilityLabel("下一项")

            if let badgeText, !badgeText.isEmpty {
                Rectangle()
                    .fill(Color.white.opacity(0.18))
                    .frame(width: 0.75, height: 11)
                    .padding(.horizontal, 2)

                Text(badgeText)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(VeyoTheme.accent)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
    }
}

private extension WorkspaceTab {
    var landscapeSymbol: String {
        switch self {
        case .mediaBin: return "square.grid.2x2"
        case .develop: return "slider.horizontal.3"
        case .workspace: return "film.stack"
        case .export: return "square.and.arrow.up"
        }
    }

    var landscapeShortTitle: String {
        switch self {
        case .mediaBin: return "素材"
        case .develop: return "调色"
        case .workspace: return "剪辑"
        case .export: return "导出"
        }
    }
}
