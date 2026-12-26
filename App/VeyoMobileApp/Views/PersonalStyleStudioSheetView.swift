import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore

/// P2 On-Device Personal Style Model Studio:
/// - Train or incrementally update personal color + beauty/body models locally
/// - Interactive multi-style branch-vs-merge prompt when new edits diverge from existing styles
/// - One-tap apply to the current photo with intensity & beauty/body preference toggles
/// - AirDrop / consent-gated cloud export of `.veyomodel.json` (Personal Sync or Base Model seed)
struct PersonalStyleStudioSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var governance: PersonalAIGovernanceManager
    /// Optional photo-apply closure when opened inside `PhotoDevelopView`.
    let recommendedModelID: UUID?
    let onApplyModel: ((PersonalStyleModel, Double, Bool) -> Void)?

    @State private var selectedModelID: UUID?
    @State private var applyIntensity: Double = 1.0
    @State private var applyBeautyBody: Bool = true
    @State private var newStyleNameDraft: String = ""
    @State private var renamingModel: PersonalStyleModel?
    @State private var renameDraft: String = ""
    @State private var isImportingWeightPack: Bool = false
    @State private var cloudUploadStatus: String?
    @State private var isUploadingToCloud: Bool = false

    init(
        governance: PersonalAIGovernanceManager,
        recommendedModelID: UUID? = nil,
        onApplyModel: ((PersonalStyleModel, Double, Bool) -> Void)? = nil
    ) {
        self._governance = Bindable(governance)
        self.recommendedModelID = recommendedModelID
        self.onApplyModel = onApplyModel
    }

    private var activeModel: PersonalStyleModel? {
        if let selectedModelID, let found = governance.personalModels.first(where: { $0.id == selectedModelID }) {
            return found
        }
        if let recommendedModelID, let found = governance.personalModels.first(where: { $0.id == recommendedModelID }) {
            return found
        }
        return governance.personalModels.first
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    trainingControlCard

                    if let plan = governance.pendingTrainingPlan {
                        branchDecisionCard(plan)
                    }

                    if let notice = governance.lastTrainingNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(VeyoTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if let cloudUploadStatus {
                        Text(cloudUploadStatus)
                            .font(.caption)
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
                    }

                    modelsListSection

                    if onApplyModel != nil, let model = activeModel {
                        applyToCurrentPhotoCard(model)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("个性化 AI 预设模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        isImportingWeightPack = true
                    } label: {
                        Label("导入权重", systemImage: "square.and.arrow.down")
                            .font(.caption.weight(.semibold))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                governance.refreshDatasetStats()
                governance.refreshBudgetSnapshot()
                if selectedModelID == nil {
                    selectedModelID = recommendedModelID ?? governance.personalModels.first?.id
                }
            }
            .fileImporter(
                isPresented: $isImportingWeightPack,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let imported = try governance.importWeightPack(from: url)
                        selectedModelID = imported.id
                        cloudUploadStatus = "已导入模型「\(imported.name)」(v\(imported.version))。"
                    } catch {
                        cloudUploadStatus = "导入失败：\(error.localizedDescription)"
                    }
                }
            }
            .alert("重命名风格模型", isPresented: Binding(
                get: { renamingModel != nil },
                set: { if !$0 { renamingModel = nil } }
            )) {
                TextField("模型名称", text: $renameDraft)
                Button("取消", role: .cancel) { renamingModel = nil }
                Button("保存") {
                    if let target = renamingModel {
                        governance.renamePersonalModel(id: target.id, newName: renameDraft)
                    }
                    renamingModel = nil
                }
            }
        }
    }

    // MARK: - 1. On-Device Training Control

    private var trainingControlCard: some View {
        let stats = governance.datasetStats
        let snap = governance.budgetSnapshot
        let canTrain = governance.isGranted(.localStyleTraining) && snap.isAllowedForBackgroundTraining

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("端侧增量训练引擎", systemImage: "sparkles.rectangle.stack")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text("\(stats.totalSamples) 条本地样本")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
            }

            Text("基于本机修图样本（含 AI 采纳确认与二次微调残差）实时计算专属权重，自动识别新风格并提示是否独立分叉。全程零上传。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            HStack(spacing: 8) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    governance.preparePersonalModelTraining()
                    if let plan = governance.pendingTrainingPlan {
                        switch plan.action {
                        case .createFirstModel(let name, _):
                            newStyleNameDraft = name
                        case .promptBranchOrMerge(_, _, _, let suggested, _):
                            newStyleNameDraft = suggested
                        default:
                            break
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if governance.isTrainingPersonalModel {
                            ProgressView().tint(VeyoTheme.onAccent)
                        } else {
                            Image(systemName: "cpu")
                        }
                        Text(governance.isTrainingPersonalModel ? "端侧训练中…" : "分析样本并训练 / 更新")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(canTrain ? VeyoTheme.onAccent : VeyoTheme.textMuted)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(canTrain ? VeyoTheme.accent : VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(governance.isTrainingPersonalModel)
            }

            if !governance.isGranted(.localStyleTraining) {
                Text("提示：请先在「AI 隐私与算力保护」中开启「本地个性化 AI 训练」。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if !snap.isAllowedForBackgroundTraining {
                Text("算力保护生效中（\(snap.status.shortBadgeTitle)），将在空闲或退出省电模式后恢复训练。")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }

    // MARK: - 2. Multi-Style Branch-vs-Merge Decision Card

    @ViewBuilder
    private func branchDecisionCard(_ plan: PersonalStyleTrainingPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("训练前风格比对结果", systemImage: "arrow.triangle.branch")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.accent)
                Spacer()
                Button("取消") {
                    governance.dismissPendingTrainingPlan()
                }
                .font(.caption2)
                .foregroundStyle(VeyoTheme.textMuted)
            }

            switch plan.action {
            case .insufficientSamples(let have, let required):
                Text("当前已采集 \(have) 条样本，再修 \(max(1, required - have)) 张照片（导出或切图时自动记录）即可开始首次训练。")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)

            case .createFirstModel(let suggestedName, let summary):
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)

                TextField("首个模型名称", text: $newStyleNameDraft)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(VeyoTheme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
                    .onAppear {
                        if newStyleNameDraft.isEmpty { newStyleNameDraft = suggestedName }
                    }

                HStack(spacing: 8) {
                    Button {
                        governance.executeTrainingCreateNew(name: newStyleNameDraft.isEmpty ? suggestedName : newStyleNameDraft, origin: .personalTrained)
                    } label: {
                        Text("生成个人模型")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        governance.executeTrainingCreateNew(name: (newStyleNameDraft.isEmpty ? suggestedName : newStyleNameDraft) + " Base", origin: .baseModelBootstrap)
                    } label: {
                        Text("存为 Base 种子")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

            case .mergeIntoExisting(let modelID, let modelName, _, let summary):
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textSecondary)

                HStack(spacing: 8) {
                    Button {
                        governance.executeTrainingMerge(into: modelID)
                    } label: {
                        Text("融合更新「\(modelName)」")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        let fallbackName = "风格分支 \(governance.personalModels.count + 1)"
                        governance.executeTrainingCreateNew(name: fallbackName)
                    } label: {
                        Text("仍新建分支")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

            case .promptBranchOrMerge(let closestID, let closestName, _, let suggestedNewName, let reason):
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textPrimary)

                TextField("新风格模型名称", text: $newStyleNameDraft)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(VeyoTheme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
                    .onAppear {
                        if newStyleNameDraft.isEmpty { newStyleNameDraft = suggestedNewName }
                    }

                HStack(spacing: 8) {
                    Button {
                        governance.executeTrainingCreateNew(name: newStyleNameDraft.isEmpty ? suggestedNewName : newStyleNameDraft)
                    } label: {
                        Text("新建独立风格预设")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.onAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        governance.executeTrainingMerge(into: closestID)
                    } label: {
                        Text("仍合并到「\(closestName)」")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.accent.opacity(0.45), lineWidth: 1))
    }

    // MARK: - 3. Saved Personal Style Models List

    private var modelsListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("我的风格模型库（\(governance.personalModels.count)）")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.textSecondary)
                Spacer()
            }

            if governance.personalModels.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "wand.and.stars")
                        .font(.title2)
                        .foregroundStyle(VeyoTheme.textMuted)
                    Text("尚未生成个人风格模型")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                    Text("开启本地 AI 训练后，正常修图并导出 3 张以上，点上方按钮即可生成你的专属风格权重。")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .frame(maxWidth: .infinity)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
            } else {
                ForEach(governance.personalModels) { model in
                    modelCard(model)
                }
            }
        }
    }

    private func modelCard(_ model: PersonalStyleModel) -> some View {
        let isSelected = activeModel?.id == model.id
        let isRecommended = recommendedModelID == model.id
        let personalExportURL = governance.prepareWeightPackExportURL(modelID: model.id, asBaseModel: false)
        let baseExportURL = governance.prepareWeightPackExportURL(modelID: model.id, asBaseModel: true)

        return HStack(spacing: 10) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                selectedModelID = model.id
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .lineLimit(1)

                        Text("v\(model.version)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(VeyoTheme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(VeyoTheme.accent.opacity(0.14), in: Capsule())

                        if isRecommended {
                            Text("最匹配当前照片")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                        }
                    }

                    Text(model.subtitle)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)

                    HStack(spacing: 8) {
                        Text(model.origin.displayBadge)
                        Text("·")
                        Text("\(model.sampleCount) 样本")
                        if model.aiSecondaryTweakCount > 0 {
                            Text("·")
                            Text("\(model.aiSecondaryTweakCount) 次微调强化")
                        }
                    }
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(VeyoTheme.textMuted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    renameDraft = model.name
                    renamingModel = model
                } label: {
                    Label("重命名", systemImage: "pencil")
                }

                if let personalExportURL {
                    ShareLink(
                        item: personalExportURL,
                        subject: Text("\(model.name) 个人模型权重"),
                        message: Text("Veyo 个人风格模型权重包（仅含数值权重，不含原图）")
                    ) {
                        Label("AirDrop 分享个人权重包", systemImage: "paperplane")
                    }
                }

                if let baseExportURL {
                    ShareLink(
                        item: baseExportURL,
                        subject: Text("\(model.name) Base Model"),
                        message: Text("Veyo 匿名化 Base Model 种子权重包")
                    ) {
                        Label("导出匿名 Base Model 种子", systemImage: "cube.box")
                    }
                }

                Button {
                    Task {
                        isUploadingToCloud = true
                        cloudUploadStatus = await governance.uploadWeightPackToConfiguredEndpoint(modelID: model.id, asBaseModel: false)
                        isUploadingToCloud = false
                    }
                } label: {
                    Label("同步权重至个人云盘", systemImage: "icloud.and.arrow.up")
                }
                .disabled(isUploadingToCloud)

                Divider()

                Button(role: .destructive) {
                    governance.deletePersonalModel(id: model.id)
                } label: {
                    Label("删除此模型", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .frame(width: 32, height: 32)
            }
        }
        .padding(12)
        .background(isSelected ? VeyoTheme.accent.opacity(0.10) : VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isSelected ? VeyoTheme.accent : VeyoTheme.border, lineWidth: isSelected ? 1.5 : 1)
        )
    }

    // MARK: - 4. Apply to Current Photo Card

    private func applyToCurrentPhotoCard(_ model: PersonalStyleModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("套用强度（\(model.name)）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text("\(Int((applyIntensity * 100).rounded()))%")
                    .font(.caption.monospacedDigit().weight(.bold))
                    .foregroundStyle(VeyoTheme.accent)
            }

            Slider(value: $applyIntensity, in: 0.2...1.2, step: 0.05)
                .tint(VeyoTheme.accent)

            if model.hasBeautyBodyProfile {
                Toggle(isOn: $applyBeautyBody) {
                    Text("同步套用我的美颜与瘦身偏好比例")
                        .font(.caption)
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                .tint(VeyoTheme.accent)
            }

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onApplyModel?(model, applyIntensity, applyBeautyBody)
                dismiss()
            } label: {
                Label("一键应用「\(model.name)」到当前照片", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)

            Text("应用后若你直接导出，微影会视为「满意」强化此模型；若你继续二次微调，微影将记录差值供下次更新模型学习。")
                .font(.caption2)
                .foregroundStyle(VeyoTheme.textMuted)
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(VeyoTheme.border, lineWidth: 1))
    }
}
