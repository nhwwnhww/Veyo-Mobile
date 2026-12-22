import ImageIO
import Photos
import SwiftUI
import UIKit
import VeyoMobileCore
import VeyoPhotoEngine

private enum SmartFilterTab: String, CaseIterable, Identifiable {
    case all
    case passed
    case rejected

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: "全部"
        case .passed: "通过"
        case .rejected: "淘汰"
        }
    }
}

/// Dedicated Smart Photo Filter (智能筛选) page with Leica-style 1:1 face crops,
/// 3-tier focus intensity rules, background passerby ignore, and closed-eye detection.
struct PhotoSmartFilterView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var viewModel: DarkroomViewModel

    @State private var options = PhotoFilterOptions()
    @State private var activeFilterTab: SmartFilterTab = .all
    @State private var resultsByID: [UUID: PhotoFocusAnalysisResult] = [:]
    @State private var manualOverrides: [UUID: Bool] = [:]
    @State private var selectedItemID: UUID?
    @State private var previewImages: [UUID: UIImage] = [:]

    @State private var isAnalyzing = false
    @State private var analyzedCount = 0
    @State private var totalToAnalyze = 0
    @State private var analysisTask: Task<Void, Never>?
    @State private var isShowingRemoveDialog = false
    @State private var isPerformingBatchAction = false
    @State private var statusBanner: String?

    private var photoItems: [MediaBinItem] {
        viewModel.mediaItems.filter { $0.assetType == .photo && $0.availability == .available }
    }

    private func decision(for id: UUID) -> PhotoFilterDecision? {
        guard let result = resultsByID[id] else { return nil }
        let base = result.evaluate(with: options)
        if let manual = manualOverrides[id] {
            return PhotoFilterDecision(
                passed: manual,
                reason: manual ? "已手动保留（覆盖自动判定）" : "已手动淘汰（覆盖自动判定）",
                headlineScore: base.headlineScore,
                evaluatedFaceCount: base.evaluatedFaceCount,
                sharpFaceCount: base.sharpFaceCount,
                closedEyeCount: base.closedEyeCount,
                ignoredBackgroundCount: base.ignoredBackgroundCount
            )
        }
        return base
    }

    private var passedItems: [MediaBinItem] {
        photoItems.filter { decision(for: $0.id)?.passed == true }
    }

    private var rejectedItems: [MediaBinItem] {
        photoItems.filter { decision(for: $0.id)?.passed == false }
    }

    private var displayedItems: [MediaBinItem] {
        switch activeFilterTab {
        case .all:
            photoItems
        case .passed:
            passedItems
        case .rejected:
            rejectedItems
        }
    }

    private var currentItem: MediaBinItem? {
        if let id = selectedItemID, let found = displayedItems.first(where: { $0.id == id }) {
            return found
        }
        return displayedItems.first
    }

    var body: some View {
        ZStack {
            VeyoTheme.canvas.ignoresSafeArea()

            VStack(spacing: 10) {
                topHeaderBar
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                controlsPanel
                    .padding(.horizontal, 14)

                if photoItems.isEmpty {
                    emptyPhotosView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if let item = currentItem {
                        heroInspectionStage(item: item)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(.horizontal, 14)
                    } else {
                        emptyFilteredTabView
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    photoFilmstripBar
                    bottomBatchActionBar
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                }
            }

            if let banner = statusBanner {
                VStack {
                    Text(banner)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.surface.opacity(0.95), in: Capsule())
                        .overlay(Capsule().stroke(VeyoTheme.accent.opacity(0.75), lineWidth: 1))
                        .padding(.top, 54)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if selectedItemID == nil {
                selectedItemID = photoItems.first?.id
            }
            if resultsByID.isEmpty && !photoItems.isEmpty {
                startAnalysis(forceAll: false)
            }
        }
        .onDisappear {
            analysisTask?.cancel()
            analysisTask = nil
        }
        .confirmationDialog(
            "移除 \(rejectedItems.count) 张未通过筛选的照片",
            isPresented: $isShowingRemoveDialog,
            titleVisibility: .visible
        ) {
            Button("仅从当前相册移除（保留原档）") {
                removeRejected(deleteOriginals: false)
            }
            Button("同时删除原始文件", role: .destructive) {
                removeRejected(deleteOriginals: true)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前处于「\(options.intensity.title)」规则，将移除所有未通过（含手动淘汰）的照片。")
        }
    }

    // MARK: - Top Header

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            Button {
                analysisTask?.cancel()
                dismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.caption.weight(.bold))
                    Text("返回")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(VeyoTheme.accent)
                    Text("智能选片 · 人脸对焦筛选")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                if isAnalyzing {
                    Text("正在识别人脸并评估对焦：\(analyzedCount)/\(totalToAnalyze)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.accent)
                } else {
                    Text("共 \(photoItems.count) 张照片 · 通过 \(passedItems.count) · 淘汰 \(rejectedItems.count)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
            }

            Spacer()

            Button {
                if isAnalyzing {
                    analysisTask?.cancel()
                    isAnalyzing = false
                } else {
                    startAnalysis(forceAll: true)
                }
            } label: {
                HStack(spacing: 4) {
                    if isAnalyzing {
                        ProgressView()
                            .scaleEffect(0.7)
                            .tint(VeyoTheme.accent)
                        Text("停止")
                    } else {
                        Image(systemName: "arrow.clockwise")
                        Text("重算")
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(photoItems.isEmpty)
        }
    }

    // MARK: - Intensity & Rule Controls

    private var controlsPanel: some View {
        VStack(spacing: 8) {
            // 3-tier intensity segmented control
            HStack(spacing: 4) {
                ForEach(PhotoFilterIntensity.allCases) { level in
                    let active = options.intensity == level
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.easeInOut(duration: 0.16)) {
                            options.intensity = level
                        }
                    } label: {
                        Text(level.title)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(active ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                active ? VeyoTheme.accent : Color.clear,
                                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))

            // Option pills + Result Filter Tabs
            HStack(spacing: 6) {
                toggleChip(
                    icon: "person.2.slash",
                    label: "忽略背景路人",
                    isOn: options.ignoreBackgroundFaces
                ) {
                    options.ignoreBackgroundFaces.toggle()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                toggleChip(
                    icon: "eye.slash",
                    label: "闭眼检测",
                    isOn: options.checkClosedEyes
                ) {
                    options.checkClosedEyes.toggle()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }

                Spacer(minLength: 2)

                HStack(spacing: 3) {
                    ForEach(SmartFilterTab.allCases) { tab in
                        let isSelected = activeFilterTab == tab
                        let count = tab == .all ? photoItems.count : (tab == .passed ? passedItems.count : rejectedItems.count)
                        Button {
                            activeFilterTab = tab
                            if let first = displayedItems.first, !displayedItems.contains(where: { $0.id == selectedItemID }) {
                                selectedItemID = first.id
                            }
                        } label: {
                            Text("\(tab.label) \(count)")
                                .font(.system(size: 10, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(isSelected ? VeyoTheme.activePill : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(VeyoTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(VeyoTheme.border, lineWidth: 1))
            }

            if isAnalyzing && totalToAnalyze > 0 {
                ProgressView(value: Double(analyzedCount), total: Double(totalToAnalyze))
                    .tint(VeyoTheme.accent)
            }
        }
    }

    private func toggleChip(icon: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isOn ? VeyoTheme.onAccent : VeyoTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isOn ? VeyoTheme.accent.opacity(0.9) : VeyoTheme.controlSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Hero Inspection Stage (Main Photo + Face Boxes + Leica 1:1 Face Crop Strip)

    private func heroInspectionStage(item: MediaBinItem) -> some View {
        let analysis = resultsByID[item.id]
        let dec = decision(for: item.id)

        return VStack(spacing: 8) {
            // Main photo with face-detection overlay boxes
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black)

                if let image = previewImages[item.id] ?? viewModel.thumbnails[item.id] {
                    GeometryReader { proxy in
                        let imgRect = aspectFitRect(imageSize: image.size, in: proxy.size)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: proxy.size.width, height: proxy.size.height)

                            if let faces = analysis?.faces, !faces.isEmpty {
                                ForEach(faces) { face in
                                    let box = face.displayRect(in: imgRect)
                                    let ignored = options.ignoreBackgroundFaces && face.isBackgroundPasserby && faces.count > 1
                                    let passed = face.passes(under: options)
                                    let strokeColor: Color = ignored ? Color.gray : (passed ? Color.green : Color.red)

                                    ZStack(alignment: .topLeading) {
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .stroke(strokeColor, style: StrokeStyle(lineWidth: ignored ? 1.0 : 1.8, dash: ignored ? [4, 3] : []))
                                            .frame(width: max(12, box.width), height: max(12, box.height))

                                        Text("#\(face.id) \(Int(face.focusScore.rounded()))")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1.5)
                                            .background(strokeColor.opacity(0.88), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                                            .offset(y: -15)
                                    }
                                    .position(x: box.midX, y: box.midY)
                                }
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                } else {
                    ProgressView().tint(VeyoTheme.accent)
                }

                // Top-left verdict badge + Top-right manual override & develop jump
                VStack {
                    HStack(spacing: 6) {
                        if let dec {
                            HStack(spacing: 5) {
                                Image(systemName: dec.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                Text(dec.passed ? "通过" : "淘汰")
                                Text("· \(Int(dec.headlineScore.rounded()))分")
                                    .monospacedDigit()
                            }
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background((dec.passed ? Color.green : Color.red).opacity(0.86), in: Capsule())
                        } else {
                            HStack(spacing: 5) {
                                ProgressView().scaleEffect(0.65).tint(.white)
                                Text("等待分析…")
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.65), in: Capsule())
                        }

                        Spacer()

                        Button {
                            Task {
                                analysisTask?.cancel()
                                await viewModel.selectAndDevelop(item: item)
                                dismiss()
                            }
                        } label: {
                            Label("去调色", systemImage: "slider.horizontal.3")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.68), in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.7))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    Spacer()

                    if let dec {
                        HStack {
                            Text(dec.reason)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer()
                            HStack(spacing: 6) {
                                Button {
                                    manualOverrides[item.id] = true
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                } label: {
                                    Text("保留")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(dec.passed ? .black : .white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(dec.passed ? Color.green : Color.white.opacity(0.18), in: Capsule())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    manualOverrides[item.id] = false
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                } label: {
                                    Text("淘汰")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(!dec.passed ? .white : .white.opacity(0.85))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(!dec.passed ? Color.red : Color.white.opacity(0.18), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.70))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(VeyoTheme.border, lineWidth: 1)
            )
            .task(id: item.id) {
                await ensurePreviewLoaded(for: item)
            }

            // Leica-Style 1:1 Face Crop Strip
            faceCropInspectionStrip(analysis: analysis)
        }
    }

    @ViewBuilder
    private func faceCropInspectionStrip(analysis: PhotoFocusAnalysisResult?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("人脸 1:1 局部对焦切片", systemImage: "face.smiling")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                if let analysis {
                    if analysis.faces.isEmpty {
                        Text(analysis.hasHumanSubject ? "人物背影/远景 · 整体 \(Int(analysis.globalSharpnessScore.rounded())) 分" : "无人脸 · 主体清晰度 \(Int(analysis.globalSharpnessScore.rounded())) 分")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(VeyoTheme.textSecondary)
                    } else {
                        Text("共识别 \(analysis.faces.count) 张人脸")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                    }
                }
            }

            if let faces = analysis?.faces, !faces.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(faces) { face in
                            let ignored = options.ignoreBackgroundFaces && face.isBackgroundPasserby && faces.count > 1
                            let passed = face.passes(under: options)
                            let borderColor: Color = ignored ? VeyoTheme.border : (passed ? Color.green : Color.red)

                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    if let data = face.cropJPEGData, let uiImg = UIImage(data: data) {
                                        Image(uiImage: uiImg)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 82, height: 82)
                                            .clipped()
                                    } else {
                                        Rectangle()
                                            .fill(VeyoTheme.controlSurface)
                                            .frame(width: 82, height: 82)
                                            .overlay(Image(systemName: "person.fill").foregroundStyle(VeyoTheme.textMuted))
                                    }

                                    Text("#\(face.id)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.68), in: Capsule())
                                        .padding(4)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(borderColor, lineWidth: 1.8)
                                )

                                HStack(spacing: 3) {
                                    Text("\(Int(face.focusScore.rounded()))分")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(ignored ? VeyoTheme.textMuted : (passed ? Color.green : Color.red))

                                    if ignored {
                                        Text("路人")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(VeyoTheme.textMuted)
                                    } else if options.checkClosedEyes && face.isEyesClosed {
                                        Text("闭眼")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(VeyoTheme.warningAmber)
                                    } else {
                                        Text(passed ? "合焦" : "跑焦")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(passed ? Color.green : Color.red)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: analysis == nil ? "hourglass" : "photo.on.rectangle.angled")
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text(analysis == nil ? "正在扫描照片并提取人脸局部…" : "本张未检测到清晰正脸，已自动改用画面主体清晰度进行评估。")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
            }
        }
        .padding(10)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - Bottom Filmstrip & Batch Actions

    private var photoFilmstripBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(displayedItems) { item in
                    let isSelected = currentItem?.id == item.id
                    let dec = decision(for: item.id)
                    let faceCount = resultsByID[item.id]?.faces.count ?? 0

                    Button {
                        selectedItemID = item.id
                    } label: {
                        ZStack {
                            if let thumb = viewModel.thumbnails[item.id] ?? previewImages[item.id] {
                                Image(uiImage: thumb)
                                    .resizable()
                                    .scaledToFill()
                            } else {
                                VeyoTheme.controlSurface
                            }
                        }
                        .frame(width: 62, height: 62)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(alignment: .topTrailing) {
                            if let dec {
                                Image(systemName: dec.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(dec.passed ? Color.green : Color.red)
                                    .background(Color.black.opacity(0.7), in: Circle())
                                    .padding(3)
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if faceCount > 0 {
                                Text("\(faceCount)脸")
                                    .font(.system(size: 8, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1.5)
                                    .background(Color.black.opacity(0.72), in: Capsule())
                                    .padding(3)
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 2.2 : 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
        }
        .frame(height: 68)
    }

    private var bottomBatchActionBar: some View {
        HStack(spacing: 10) {
            Button {
                let ids = Set(passedItems.map(\.id))
                guard !ids.isEmpty else { return }
                viewModel.setRating(5, for: ids)
                showBanner("已将 \(ids.count) 张通过照片标为 5★，可在素材页按星级筛选")
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "star.fill")
                        .foregroundStyle(VeyoTheme.ratingStar)
                    Text("通过标 5★ (\(passedItems.count))")
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(passedItems.isEmpty ? VeyoTheme.textMuted : VeyoTheme.textPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(VeyoTheme.controlSurface, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(passedItems.isEmpty || isPerformingBatchAction)

            Button {
                isShowingRemoveDialog = true
            } label: {
                HStack(spacing: 5) {
                    if isPerformingBatchAction {
                        ProgressView().scaleEffect(0.8).tint(.white)
                    } else {
                        Image(systemName: "trash")
                    }
                    Text("移除淘汰 (\(rejectedItems.count))")
                        .monospacedDigit()
                        .lineLimit(1)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(rejectedItems.isEmpty ? VeyoTheme.textMuted : .white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(
                    rejectedItems.isEmpty ? VeyoTheme.destructive.opacity(0.28) : VeyoTheme.destructive,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(rejectedItems.isEmpty || isPerformingBatchAction)
        }
    }

    // MARK: - Empty States

    private var emptyPhotosView: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.rectangle.badge.plus")
                .font(.system(size: 38))
                .foregroundStyle(VeyoTheme.textMuted)
            Text("当前相册暂无可筛选的照片")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textPrimary)
            Text("请先导入 CR3 / DNG / HEIC / JPG 照片后再使用智能人脸对焦筛选。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .padding(24)
    }

    private var emptyFilteredTabView: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 34))
                .foregroundStyle(VeyoTheme.textMuted)
            Text("当前分组暂无照片")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(VeyoTheme.textSecondary)
            Button("查看全部照片") {
                activeFilterTab = .all
            }
            .buttonStyle(.bordered)
            .tint(VeyoTheme.accent)
        }
    }

    // MARK: - Background Culling Pipeline

    private func startAnalysis(forceAll: Bool) {
        analysisTask?.cancel()
        let targets = forceAll ? photoItems : photoItems.filter { resultsByID[$0.id] == nil }
        guard !targets.isEmpty else { return }

        if forceAll {
            resultsByID.removeAll()
            manualOverrides.removeAll()
        }

        isAnalyzing = true
        analyzedCount = 0
        totalToAnalyze = targets.count

        let jobs = targets.map { item in
            PhotoCullingJob(id: item.id, url: item.url, photoLocalIdentifier: item.photoLocalIdentifier)
        }

        analysisTask = Task {
            let engine = PhotoFocusCullingEngine()
            let maxConcurrency = 3
            var nextIndex = 0

            await withTaskGroup(of: PhotoFocusAnalysisResult?.self) { group in
                func enqueueNext() {
                    guard nextIndex < jobs.count else { return }
                    let job = jobs[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        guard !Task.isCancelled else { return nil }
                        guard let cg = await Self.loadAnalysisCGImage(for: job, maxPixelSize: 2048) else {
                            return nil
                        }
                        guard !Task.isCancelled else { return nil }
                        return engine.analyze(cgImage: cg, assetID: job.id)
                    }
                }

                for _ in 0..<min(maxConcurrency, jobs.count) {
                    enqueueNext()
                }

                for await maybeResult in group {
                    if Task.isCancelled { break }
                    if let res = maybeResult {
                        await MainActor.run {
                            resultsByID[res.assetID] = res
                            analyzedCount += 1
                        }
                    } else {
                        await MainActor.run {
                            analyzedCount += 1
                        }
                    }
                    enqueueNext()
                }
            }

            await MainActor.run {
                isAnalyzing = false
            }
        }
    }

    private func removeRejected(deleteOriginals: Bool) {
        let ids = Set(rejectedItems.map(\.id))
        guard !ids.isEmpty else { return }
        isPerformingBatchAction = true
        Task {
            await viewModel.removeItemsFromProject(ids: ids, deleteOriginalFiles: deleteOriginals)
            for id in ids {
                resultsByID.removeValue(forKey: id)
                manualOverrides.removeValue(forKey: id)
                previewImages.removeValue(forKey: id)
            }
            if let current = selectedItemID, ids.contains(current) {
                selectedItemID = displayedItems.first?.id
            }
            isPerformingBatchAction = false
            showBanner("已移除 \(ids.count) 张未通过照片")
        }
    }

    private func ensurePreviewLoaded(for item: MediaBinItem) async {
        if previewImages[item.id] != nil { return }
        let job = PhotoCullingJob(id: item.id, url: item.url, photoLocalIdentifier: item.photoLocalIdentifier)
        if let cg = await Self.loadAnalysisCGImage(for: job, maxPixelSize: 1600) {
            previewImages[item.id] = UIImage(cgImage: cg)
        }
    }

    private func showBanner(_ text: String) {
        statusBanner = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.4))
            if statusBanner == text {
                statusBanner = nil
            }
        }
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

    // MARK: - High-Speed Image Loader (Files/CR3 + Photos Library)

    private struct PhotoCullingJob: Sendable {
        let id: UUID
        let url: URL
        let photoLocalIdentifier: String?
    }

    private static func loadAnalysisCGImage(for job: PhotoCullingJob, maxPixelSize: Int) async -> CGImage? {
        if let localID = job.photoLocalIdentifier, !localID.isEmpty {
            if let phCG = await loadCGImageFromPhotos(localIdentifier: localID, maxPixelSize: maxPixelSize) {
                return phCG
            }
        }

        let didAccess = job.url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { job.url.stopAccessingSecurityScopedResource() }
        }

        guard let source = CGImageSourceCreateWithURL(job.url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func loadCGImageFromPhotos(localIdentifier: String, maxPixelSize: Int) async -> CGImage? {
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
        guard let asset = fetched.firstObject else { return nil }

        return await withCheckedContinuation { continuation in
            let opts = PHImageRequestOptions()
            opts.deliveryMode = .highQualityFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = true
            opts.isSynchronous = false

            let target = CGSize(width: maxPixelSize, height: maxPixelSize)
            let resumed = CullingLockedOnce()
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: target,
                contentMode: .aspectFit,
                options: opts
            ) { image, info in
                let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if isDegraded { return }
                if resumed.trySet() {
                    continuation.resume(returning: image?.cgImage)
                }
            }
        }
    }
}

private final class CullingLockedOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func trySet() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
