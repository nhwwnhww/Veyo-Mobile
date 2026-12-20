import SwiftUI
import VeyoPhotoEngine

struct SmartEnhanceSheetView: View {
    @Bindable var viewModel: DarkroomViewModel

    var body: some View {
        VStack(spacing: 12) {
            headerBar
            diagnosisBanner
            recommendationStrip
            intensityControl
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(VeyoTheme.surface.ignoresSafeArea())
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            Button("取消") {
                viewModel.cancelSmartEnhance()
            }
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(VeyoTheme.textSecondary)

            Spacer()

            HStack(spacing: 5) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(VeyoTheme.accent)
                Text("智能风格推荐")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
            }

            Spacer()

            Button("应用") {
                viewModel.commitSmartEnhance()
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(
                canApply ? VeyoTheme.onAccent : VeyoTheme.textMuted
            )
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(canApply ? VeyoTheme.accent : VeyoTheme.controlSurface)
            )
            .disabled(!canApply)
        }
    }

    private var canApply: Bool {
        !viewModel.isAnalyzingSmartEnhance && viewModel.smartEnhanceSelectedStyleID != nil
    }

    // MARK: - Diagnosis Banner

    private var diagnosisBanner: some View {
        Group {
            if viewModel.isAnalyzingSmartEnhance {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(VeyoTheme.accent)
                    Text("正在分析画面影调与色彩特征…")
                        .font(.system(size: 12))
                        .foregroundStyle(VeyoTheme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VeyoTheme.controlSurface)
                )
            } else if let analysis = viewModel.smartEnhanceSession?.analysis {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(analysis.detectedKey.displayTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(VeyoTheme.onActivePill)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(VeyoTheme.activePill)
                            )
                            .fixedSize()

                        if let portraitBadge = analysis.portraitContext.displayBadge {
                            HStack(spacing: 4) {
                                Image(systemName: "person.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(portraitBadge)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(VeyoTheme.accent.opacity(0.16))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(VeyoTheme.accent.opacity(0.45), lineWidth: 0.8)
                            )
                            .fixedSize()
                        } else if viewModel.smartEnhanceSceneOverride == .general {
                            HStack(spacing: 4) {
                                Image(systemName: "photo")
                                    .font(.system(size: 9, weight: .semibold))
                                Text(AutoEnhanceSceneOverride.general.displayTitle)
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule()
                                    .fill(VeyoTheme.canvas.opacity(0.55))
                            )
                            .overlay(
                                Capsule()
                                    .stroke(VeyoTheme.border, lineWidth: 0.8)
                            )
                            .fixedSize()
                        }

                        Spacer(minLength: 0)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        Text(analysis.diagnosisText)
                            .font(.system(size: 12))
                            .foregroundStyle(VeyoTheme.textSecondary)
                            .lineLimit(1)
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 4)

                        sceneOverrideMenu
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(VeyoTheme.controlSurface)
                )
            }
        }
    }

    private var sceneOverrideMenu: some View {
        let isOverridden = viewModel.smartEnhanceSceneOverride != .auto
        return Menu {
            ForEach(AutoEnhanceSceneOverride.allCases) { mode in
                Button {
                    viewModel.overrideSmartEnhanceScene(mode)
                } label: {
                    if viewModel.smartEnhanceSceneOverride == mode {
                        Label(mode.displayTitle, systemImage: "checkmark")
                    } else {
                        Text(mode.displayTitle)
                    }
                }
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("改场景")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(isOverridden ? VeyoTheme.accent : VeyoTheme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isOverridden ? VeyoTheme.accent.opacity(0.14) : VeyoTheme.canvas.opacity(0.45))
            )
            .overlay(
                Capsule()
                    .stroke(
                        isOverridden ? VeyoTheme.accent.opacity(0.45) : VeyoTheme.border.opacity(0.9),
                        lineWidth: 0.7
                    )
            )
            .fixedSize()
        }
    }

    // MARK: - Style Recommendation Strip

    private var recommendationStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if viewModel.isAnalyzingSmartEnhance {
                    ForEach(0..<4, id: \.self) { _ in
                        placeholderCard
                    }
                } else if let recommendations = viewModel.smartEnhanceSession?.recommendations {
                    ForEach(recommendations) { rec in
                        styleCard(for: rec)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var placeholderCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(VeyoTheme.controlSurface)
                .frame(width: 96, height: 74)
                .overlay {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(VeyoTheme.textMuted)
                }

            RoundedRectangle(cornerRadius: 3)
                .fill(VeyoTheme.controlSurface)
                .frame(width: 64, height: 11)

            RoundedRectangle(cornerRadius: 3)
                .fill(VeyoTheme.controlSurface)
                .frame(width: 48, height: 9)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(VeyoTheme.canvas.opacity(0.65))
        )
    }

    private func styleCard(for recommendation: AutoStyleRecommendation) -> some View {
        let isSelected = viewModel.smartEnhanceSelectedStyleID == recommendation.id

        return Button {
            viewModel.selectSmartEnhanceStyle(recommendation.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let thumb = viewModel.smartEnhanceThumbnails[recommendation.id] {
                            Image(uiImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        } else {
                            VeyoTheme.controlSurface
                                .overlay {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .tint(VeyoTheme.textMuted)
                                }
                        }
                    }
                    .frame(width: 96, height: 74)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Text("\(recommendation.matchScore)%")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(Color.black.opacity(0.68))
                        )
                        .padding(4)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(recommendation.name)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isSelected ? VeyoTheme.accent : VeyoTheme.textPrimary)
                        .lineLimit(1)

                    Text(recommendation.reasonBadge)
                        .font(.system(size: 10))
                        .foregroundStyle(VeyoTheme.textMuted)
                        .lineLimit(1)
                }
                .frame(width: 96, alignment: .leading)
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(isSelected ? VeyoTheme.accent.opacity(0.14) : VeyoTheme.canvas.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 1.5 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Intensity Control

    private var intensityControl: some View {
        VStack(spacing: 6) {
            HStack {
                Text("风格强度")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VeyoTheme.textSecondary)

                Spacer()

                Text("\(Int((viewModel.smartEnhanceIntensity * 100).rounded()))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(VeyoTheme.textPrimary)
            }

            VeyoPrecisionSlider(
                value: Binding(
                    get: { viewModel.smartEnhanceIntensity },
                    set: { viewModel.updateSmartEnhanceIntensity($0) }
                ),
                range: 0.0...1.0,
                step: 0.01,
                showsTicks: false
            )
            .disabled(!canApply)
            .opacity(canApply ? 1.0 : 0.45)
        }
        .padding(.top, 2)
    }
}
