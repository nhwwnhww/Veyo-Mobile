import SwiftUI
import UIKit
import VeyoMobileCore

/// Shared grabber strip at the top of Develop bottom drawer supporting tap & vertical drag only.
struct DevelopDrawerGrabber: View {
    let isExpanded: Bool
    let collapsedTitle: String
    let onSetExpanded: (Bool) -> Void

    var body: some View {
        VStack(spacing: isExpanded ? 0 : 4) {
            Capsule()
                .fill(Color.white.opacity(0.36))
                .frame(width: 38, height: 4)

            if !isExpanded {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                    Text(collapsedTitle)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: isExpanded ? 24 : 36)
        .contentShape(Rectangle())
        .onTapGesture {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onSetExpanded(!isExpanded)
        }
        .gesture(
            DragGesture(minimumDistance: 8)
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    guard abs(dy) > abs(dx) else { return }
                    if dy > 24 && isExpanded {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSetExpanded(false)
                    } else if dy < -24 && !isExpanded {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSetExpanded(true)
                    }
                }
        )
    }
}

/// Shared thumb-friendly 5-star rating panel for both Video and Photo Develop drawers.
struct DevelopRatingPanelView: View {
    let rating: Int
    let isEnabled: Bool
    let onSetRating: (Int) -> Void

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.22)

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("星级评分", systemImage: "star.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)

                Spacer()

                Text(rating > 0 ? "\(rating) 星" : "未评分")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(rating > 0 ? accent : .white.opacity(0.5))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: Capsule())

                Button("清除评分") {
                    onSetRating(0)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(rating > 0 ? .red.opacity(0.9) : .white.opacity(0.32))
                .disabled(!isEnabled || rating == 0)
            }

            HStack(spacing: 8) {
                ForEach(1...5, id: \.self) { star in
                    let active = rating >= star
                    Button {
                        onSetRating(rating == star ? 0 : star)
                    } label: {
                        Image(systemName: active ? "star.fill" : "star")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(active ? accent : .white.opacity(0.32))
                            .frame(minWidth: 48, maxWidth: .infinity, minHeight: 50)
                            .background(
                                active ? accent.opacity(0.16) : Color.white.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(active ? accent.opacity(0.6) : Color.white.opacity(0.08), lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .accessibilityLabel("\(star) 星")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

struct GradingControlsDeckView: View {
    private enum VideoDeckMode: String, CaseIterable, Identifiable {
        case grade
        case rating

        var id: String { rawValue }

        var title: String {
            switch self {
            case .grade: return "调色"
            case .rating: return "评分"
            }
        }

        var icon: String {
            switch self {
            case .grade: return "slider.horizontal.3"
            case .rating: return "star.fill"
            }
        }
    }

    let grade: MobileGradeConfiguration
    @Binding var selectedParameter: GradeParameter
    let rating: Int
    let isDrawerExpanded: Bool
    let isEnabled: Bool
    let hasSelectedItem: Bool
    let onToggleDrawer: (Bool) -> Void
    let onSetRating: (Int) -> Void
    let onSelectProfile: (ColorInputProfile) -> Void
    let onChangeValue: (Double) -> Void
    let onResetSelected: () -> Void
    let onResetAll: () -> Void

    @State private var activeMode: VideoDeckMode = .grade

    private let accent = Color(red: 0.96, green: 0.56, blue: 0.22)

    private var activeValue: Double {
        grade.basic[selectedParameter]
    }

    var body: some View {
        VStack(spacing: isDrawerExpanded ? 10 : 0) {
            DevelopDrawerGrabber(
                isExpanded: isDrawerExpanded,
                collapsedTitle: "调色 / 评分",
                onSetExpanded: onToggleDrawer
            )

            if isDrawerExpanded {
                // Mode switcher row: 调色 | 评分
                HStack(spacing: 8) {
                    ForEach(VideoDeckMode.allCases) { mode in
                        let selected = activeMode == mode
                        Button {
                            activeMode = mode
                        } label: {
                            Label(mode.title, systemImage: mode.icon)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? .black : .white.opacity(0.8))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    selected ? accent : Color.white.opacity(0.08),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    if activeMode == .grade {
                        Button {
                            onResetAll()
                        } label: {
                            Label("全部重置", systemImage: "arrow.counterclockwise")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(!grade.basic.isDefault ? 0.9 : 0.35))
                        }
                        .disabled(!isEnabled || grade.basic.isDefault)
                    }
                }
                .padding(.horizontal, 2)

                if activeMode == .grade {
                    videoGradingContent
                } else {
                    DevelopRatingPanelView(
                        rating: rating,
                        isEnabled: hasSelectedItem,
                        onSetRating: onSetRating
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, isDrawerExpanded ? 10 : 4)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var videoGradingContent: some View {
        VStack(spacing: 12) {
            // 1. CST One-Tap Profile Switcher
            HStack(spacing: 6) {
                ForEach(ColorInputProfile.allCases) { profile in
                    let isSelected = grade.inputProfile == profile
                    Button {
                        onSelectProfile(profile)
                    } label: {
                        Text(profile.shortLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? .black : .white.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? accent : Color.white.opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .disabled(!isEnabled)
                }
            }

            // 2. Single Precision Slider + Reset Current
            VStack(spacing: 6) {
                HStack {
                    Text(selectedParameter.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)

                    Text(selectedParameter.formattedValue(activeValue))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(accent)

                    Spacer()

                    Button {
                        onResetSelected()
                    } label: {
                        Text("重置当前")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(abs(activeValue) > 1e-4 ? 0.9 : 0.35))
                    }
                    .disabled(!isEnabled || abs(activeValue) <= 1e-4)
                }

                Slider(
                    value: Binding(
                        get: { activeValue },
                        set: { onChangeValue($0) }
                    ),
                    in: selectedParameter.range,
                    step: selectedParameter.step
                )
                .tint(accent)
                .disabled(!isEnabled)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            // 3. Horizontal Parameter Icon Switcher
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(GradeParameter.allCases) { param in
                        let isSelected = selectedParameter == param
                        let isModified = abs(grade.basic[param]) > 1e-4
                        Button {
                            selectedParameter = param
                        } label: {
                            VStack(spacing: 5) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: param.systemImage)
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(isSelected ? accent : .white.opacity(0.8))
                                        .frame(width: 44, height: 34)
                                        .background(
                                            isSelected ? accent.opacity(0.18) : Color.white.opacity(0.06),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(isSelected ? accent.opacity(0.85) : .clear, lineWidth: 1)
                                        )

                                    if isModified {
                                        Circle()
                                            .fill(accent)
                                            .frame(width: 5, height: 5)
                                            .offset(x: -4, y: 4)
                                    }
                                }

                                Text(param.displayName)
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .white : .white.opacity(0.6))
                            }
                            .frame(minWidth: 50)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }
}
