import PhotosUI
import SwiftUI
import VeyoMobileCore

/// Smart Templates gallery inside the Home "灵感" tab, supporting video & photo-reel templates
/// with one-tap batch Photos selection and automatic Workspace timeline assembly.
struct SmartTemplatesView: View {
    @Bindable var viewModel: DarkroomViewModel

    private let filterOptions = ["全部", "旅拍", "照片快闪", "人像", "Vlog"]
    @State private var selectedFilter: String = "全部"
    @State private var activeTemplate: VeyoSmartTemplate? = nil

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    private var filteredTemplates: [VeyoSmartTemplate] {
        let all = viewModel.allSmartTemplates
        guard selectedFilter != "全部" else { return all }
        return all.filter { $0.category == selectedFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Category filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(filterOptions, id: \.self) { option in
                            let isSelected = selectedFilter == option
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    selectedFilter = option
                                }
                            } label: {
                                Text(option)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(isSelected ? VeyoTheme.accent : VeyoTheme.surface)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }

                // 2-column template cards
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(filteredTemplates) { template in
                        Button {
                            activeTemplate = template
                        } label: {
                            SmartTemplateCard(template: template)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)

                Text("选择模板后批量导入对应数量的视频或照片，微影将自动裁切节奏、挂载转场与配乐并直接打开时间线。")
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textMuted)
                    .padding(.horizontal, 18)
                    .padding(.top, 2)
            }
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .sheet(item: $activeTemplate) { template in
            SmartTemplateApplySheet(viewModel: viewModel, template: template)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

private struct SmartTemplateCard: View {
    let template: VeyoSmartTemplate

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Visual cover banner
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [
                        Color(hex: template.accentHex).opacity(0.65),
                        Color(hex: template.secondaryHex)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 108)

                // Subtle timeline bar preview motif
                VStack {
                    Spacer()
                    HStack(spacing: 3) {
                        ForEach(template.slots) { slot in
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(Color.white.opacity(0.32))
                                .frame(height: 7)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                }

                HStack {
                    Text(template.mediaSummaryLabel)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.45), in: Capsule())

                    Spacer()

                    Image(systemName: template.symbolName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(10)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(template.title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                    .lineLimit(1)

                Text(template.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Label("\(template.slotCount) 镜", systemImage: "film")
                    Text("·")
                    Text(String(format: "%.1fs", template.totalDurationSeconds))
                        .monospacedDigit()
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(hex: template.accentHex))
                .padding(.top, 2)
            }
            .padding(11)
        }
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }
}

/// Detail & 1-tap apply sheet for a Smart Template: storyboard slots preview, optional BGM picker, and ordered PhotosPicker.
private struct SmartTemplateApplySheet: View {
    @Bindable var viewModel: DarkroomViewModel
    let template: VeyoSmartTemplate
    @Environment(\.dismiss) private var dismiss

    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var selectedMusicID: UUID? = nil

    private var pickerFilter: PHPickerFilter {
        if template.isPhotoOnly { return .images }
        if template.isVideoOnly { return .videos }
        return .any(of: [.videos, .images])
    }

    private var selectedMusicItem: LocalMusicLibraryItem? {
        guard let id = selectedMusicID else { return nil }
        return viewModel.musicLibrary.items.first(where: { $0.id == id })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        // Summary header card
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: template.symbolName)
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(Color(hex: template.accentHex))
                                Text(template.title)
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)
                            }

                            Text(template.subtitle)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)

                            HStack(spacing: 8) {
                                templateMetaPill(icon: "film", text: "\(template.slotCount) 个分镜")
                                templateMetaPill(icon: "clock", text: String(format: "约 %.1f 秒", template.totalDurationSeconds))
                                templateMetaPill(
                                    icon: template.muteOriginalAudio ? "speaker.slash" : "speaker.wave.2",
                                    text: template.muteOriginalAudio ? "默认原声关" : "保留原声"
                                )
                            }
                            .padding(.top, 2)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                        // Storyboard slots preview
                        VStack(alignment: .leading, spacing: 8) {
                            Text("分镜节奏编排（按选择顺序自动填入）")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(Array(template.slots.enumerated()), id: \.element.id) { idx, slot in
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 4) {
                                                Text("镜 \(idx + 1)")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundStyle(Color(hex: template.accentHex))
                                                Spacer()
                                                Text(String(format: "%.1fs", slot.durationSeconds))
                                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(.white.opacity(0.85))
                                            }
                                            Text(slot.label)
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            HStack(spacing: 4) {
                                                Text(slot.mediaRequirement.displayBadge)
                                                if abs(slot.speed - 1.0) > 0.01 {
                                                    Text(String(format: "· %.2gx", slot.speed))
                                                        .foregroundStyle(.teal)
                                                }
                                            }
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                        }
                                        .padding(10)
                                        .frame(width: 112, alignment: .leading)
                                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))

                                        if idx < template.slots.count - 1 && slot.transitionToNext != .none {
                                            VStack(spacing: 2) {
                                                Image(systemName: slot.transitionToNext.systemImage)
                                                    .font(.system(size: 10))
                                                Text(slot.transitionToNext.displayName)
                                                    .font(.system(size: 9))
                                            }
                                            .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }

                        // Optional BGM auto-attachment from local Music Library
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("自动配乐（来自本地音乐库）")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if selectedMusicID != nil {
                                    Text("含淡入淡出")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.teal)
                                }
                            }

                            if viewModel.musicLibrary.items.isEmpty {
                                Text("本地音乐库暂无曲目；套用模板进入时间线后仍可随时添加背景音乐。")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .padding(11)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                            } else {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        Button {
                                            selectedMusicID = nil
                                        } label: {
                                            Text("暂不配乐")
                                                .font(.system(size: 12, weight: selectedMusicID == nil ? .semibold : .medium))
                                                .foregroundStyle(selectedMusicID == nil ? .black : .white.opacity(0.8))
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 7)
                                                .background(selectedMusicID == nil ? Color.white : Color.white.opacity(0.1), in: Capsule())
                                        }
                                        .buttonStyle(.plain)

                                        ForEach(viewModel.musicLibrary.items) { music in
                                            let active = selectedMusicID == music.id
                                            Button {
                                                selectedMusicID = music.id
                                            } label: {
                                                HStack(spacing: 5) {
                                                    Image(systemName: "music.note")
                                                        .font(.system(size: 10))
                                                    Text(music.title)
                                                        .font(.system(size: 12, weight: active ? .semibold : .medium))
                                                        .lineLimit(1)
                                                }
                                                .foregroundStyle(active ? .black : .white.opacity(0.85))
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 7)
                                                .background(active ? Color.teal : Color.white.opacity(0.1), in: Capsule())
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }

                // Bottom primary CTA
                VStack(spacing: 8) {
                    if viewModel.isApplyingSmartTemplate {
                        HStack(spacing: 8) {
                            ProgressView().tint(.white)
                            Text("正在自动装配时间线工程…")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                    } else {
                        PhotosPicker(
                            selection: $pickedItems,
                            maxSelectionCount: template.slotCount,
                            selectionBehavior: .ordered,
                            matching: pickerFilter,
                            photoLibrary: .shared()
                        ) {
                            SmartTemplateApplyButtonLabel(
                                slotCount: template.slotCount,
                                isPhotoOnly: template.isPhotoOnly,
                                isVideoOnly: template.isVideoOnly,
                                accentHex: template.accentHex
                            )
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(white: 0.08))
            }
            .background(Color(white: 0.08).ignoresSafeArea())
            .navigationTitle("模板详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .onAppear {
                if selectedMusicID == nil, let recCat = template.recommendedMusicCategory {
                    selectedMusicID = viewModel.musicLibrary.items.first(where: { $0.category == recCat })?.id
                        ?? viewModel.musicLibrary.items.first?.id
                }
            }
            .onChange(of: pickedItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let chosen = newItems
                let music = selectedMusicItem
                Task { @MainActor in
                    pickedItems = []
                    let success = await viewModel.applySmartTemplate(
                        template,
                        pickedItems: chosen,
                        selectedMusicItem: music
                    )
                    if success {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func templateMetaPill(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
            Text(text)
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.1), in: Capsule())
    }
}

/// Standalone non-isolated View struct for Swift 6 `PhotosPicker` label safety.
private struct SmartTemplateApplyButtonLabel: View {
    let slotCount: Int
    let isPhotoOnly: Bool
    let isVideoOnly: Bool
    let accentHex: UInt32

    private var noun: String {
        if isPhotoOnly { return "张照片" }
        if isVideoOnly { return "段视频" }
        return "个素材"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wand.and.stars")
                .font(.system(size: 15, weight: .bold))
            Text("选择最多 \(slotCount) \(noun)一键成片")
                .font(.system(size: 15, weight: .bold))
        }
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 13)
        .background(Color(hex: accentHex), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}
