import SwiftUI
import UniformTypeIdentifiers
import VeyoMobileCore

private enum AIGovernanceHubTab: String, CaseIterable, Identifiable {
    case privacyAndCompute
    case cloudModelHub
    case cameraAdapters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .privacyAndCompute: return "隐私与算力"
        case .cloudModelHub: return "云端模型库"
        case .cameraAdapters: return "相机补丁包"
        }
    }
}

/// Unified AI Privacy, Compute Guard, Cloud Tiered Model Hub (P5), and Camera Adapter Packs (P5) sheet.
struct AIPrivacyGovernanceSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var governance: PersonalAIGovernanceManager

    @State private var activeTab: AIGovernanceHubTab = .privacyAndCompute
    @State private var selectedTierFilter: AIModelSizeTier? = nil
    @State private var pendingConsentScope: PrivacyConsentScope?
    @State private var cloudDriveRootURL: String = ""
    @State private var modelCatalogURL: String = ""
    @State private var cameraAdapterCatalogURL: String = ""
    @State private var weightSyncEndpointURL: String = ""
    @State private var endpointsSavedToast: Bool = false
    @State private var isConfirmingClearSamples: Bool = false
    @State private var isConfirmingResetPolicy: Bool = false
    @State private var isShowingPersonalStyleStudio: Bool = false
    @State private var isImportingAdapterFile: Bool = false
    @State private var airDropPolicyURL: URL?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("功能分区", selection: $activeTab) {
                    ForEach(AIGovernanceHubTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(VeyoTheme.canvas)

                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        switch activeTab {
                        case .privacyAndCompute:
                            computeGuardCard
                            consentSectionCard
                            localDatasetCard
                            localPolicyEndpointsCard
                        case .cloudModelHub:
                            cloudModelHubOverviewCard
                            cloudModelTierFilterRow
                            cloudModelCardsList
                        case .cameraAdapters:
                            cameraAdapterOverviewCard
                            builtInFormatsSectionCard
                            onDemandCameraAdaptersSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 28)
                }
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("AI 与模型中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                syncDraftEndpointsFromPolicy()
                governance.refreshBudgetSnapshot()
                governance.refreshDatasetStats()
                airDropPolicyURL = governance.prepareAirDropPolicyURL()
            }
            .alert(
                pendingConsentScope?.title ?? "隐私授权确认",
                isPresented: Binding(
                    get: { pendingConsentScope != nil },
                    set: { if !$0 { pendingConsentScope = nil } }
                )
            ) {
                Button("暂不开启", role: .cancel) {
                    pendingConsentScope = nil
                }
                Button("同意并开启") {
                    if let scope = pendingConsentScope {
                        governance.setConsent(true, for: scope)
                        airDropPolicyURL = governance.prepareAirDropPolicyURL()
                    }
                    pendingConsentScope = nil
                }
            } message: {
                Text(pendingConsentScope?.firstTimeConsentPrompt ?? "")
            }
            .alert("清空本地修图样本？", isPresented: $isConfirmingClearSamples) {
                Button("取消", role: .cancel) {}
                Button("清空样本", role: .destructive) {
                    governance.clearAllLocalSamples()
                }
            } message: {
                Text("将永久删除本机 style_samples.jsonl 中的所有历史修图特征日志，不会影响你的任何照片或已保存预设。")
            }
            .sheet(isPresented: $isShowingPersonalStyleStudio) {
                PersonalStyleStudioSheetView(governance: governance)
            }
            .fileImporter(
                isPresented: $isImportingAdapterFile,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    governance.importCameraAdapterPack(from: url)
                }
            }
            .alert("重置本地策略文件？", isPresented: $isConfirmingResetPolicy) {
                Button("取消", role: .cancel) {}
                Button("全部重置", role: .destructive) {
                    governance.resetPolicyToDefaults()
                    syncDraftEndpointsFromPolicy()
                    airDropPolicyURL = governance.prepareAirDropPolicyURL()
                }
            } message: {
                Text("将关闭所有 AI 与云盘授权开关，并清空本机 local_policy.json 中保存的云盘链接。")
            }
        }
    }

    // MARK: - Tab 1: Privacy & Compute Guard

    private var computeGuardCard: some View {
        let snap = governance.budgetSnapshot
        let statusTint: Color = {
            switch snap.status {
            case .ready: return .green
            case .deferredUntilIdle: return .orange
            case .pausedLowPowerMode, .pausedThermal, .pausedMemoryPressure, .lagWarningSuggested: return .orange
            case .autoDisabledSevereLag: return .red
            }
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("端侧算力与流畅度保护", systemImage: "cpu")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text(snap.status.shortBadgeTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(statusTint.opacity(0.15), in: Capsule())
            }

            Text(snap.status.detailMessage)
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            HStack(spacing: 10) {
                telemetryChip(
                    icon: "battery.100.bolt",
                    label: snap.telemetry.isLowPowerModeEnabled ? "省电模式" : (snap.telemetry.isChargingOrPluggedIn ? "充电中" : "电池正常")
                )
                telemetryChip(
                    icon: "thermometer.medium",
                    label: "温度：\(snap.telemetry.thermalLevel.displayTitle)"
                )
            }

            Text("推荐模型规格：\(snap.recommendedModelTierHint)")
                .font(.caption2)
                .foregroundStyle(VeyoTheme.textMuted)

            Divider().overlay(VeyoTheme.border)

            Toggle(isOn: Binding(
                get: { governance.policy.computeProtection.autoPauseInLowPowerMode },
                set: { val in governance.updateComputeProtection { $0.autoPauseInLowPowerMode = val } }
            )) {
                Text("省电模式下自动关闭 AI 训练与分析")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textPrimary)
            }
            .tint(VeyoTheme.accent)

            Toggle(isOn: Binding(
                get: { governance.policy.computeProtection.autoPauseOnThermalThrottle },
                set: { val in governance.updateComputeProtection { $0.autoPauseOnThermalThrottle = val } }
            )) {
                Text("机身发热时自动暂停 AI 任务")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textPrimary)
            }
            .tint(VeyoTheme.accent)

            Toggle(isOn: Binding(
                get: { governance.policy.computeProtection.autoDisableOnSevereLag },
                set: { val in governance.updateComputeProtection { $0.autoDisableOnSevereLag = val } }
            )) {
                Text("检测到严重卡顿时自动熔断关闭 AI 分析")
                    .font(.caption)
                    .foregroundStyle(VeyoTheme.textPrimary)
            }
            .tint(VeyoTheme.accent)
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private func telemetryChip(icon: String, label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(VeyoTheme.accent)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(VeyoTheme.controlSurface, in: Capsule())
    }

    private var consentSectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("隐私与显式授权（默认全部关闭）", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(VeyoTheme.textPrimary)

            Text("未经你明确开启，微影绝不会在后台收集样本或向云端上传任何模型权重与链接。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            ForEach(PrivacyConsentScope.allCases) { scope in
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { governance.isGranted(scope) },
                        set: { newValue in
                            if newValue {
                                pendingConsentScope = scope
                            } else {
                                governance.setConsent(false, for: scope)
                                airDropPolicyURL = governance.prepareAirDropPolicyURL()
                            }
                        }
                    )) {
                        HStack(spacing: 6) {
                            Text(scope.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(VeyoTheme.textPrimary)
                            if scope.involvesOutboundUpload {
                                Text("涉及上传")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .tint(VeyoTheme.accent)

                    Text(scope.summary)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textMuted)
                }
                .padding(.vertical, 2)

                if scope != PrivacyConsentScope.allCases.last {
                    Divider().overlay(VeyoTheme.border.opacity(0.6))
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var localDatasetCard: some View {
        let stats = governance.datasetStats
        let sizeText = ByteCountFormatter.string(fromByteCount: stats.fileSizeBytes, countStyle: .file)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本地修图特征样本库", systemImage: "chart.bar.doc.horizontal")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text("\(stats.totalSamples) 条 · \(sizeText)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
            }

            Text("仅记录修图前后 16 阶直方图、高光/阴影/RAW 宽容度、滑块参数、场景时段与美颜瘦身比例，不保存原图。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            HStack(spacing: 8) {
                statPill(title: "手动修图", value: "\(stats.manualEditCount)")
                statPill(title: "AI 满意", value: "\(stats.aiAcceptedCount)")
                statPill(title: "二次微调", value: "\(stats.aiSecondaryTweakCount)")
                statPill(title: "含美颜/RAW", value: "\(stats.beautyBodySampleCount)/\(stats.rawSampleCount)")
            }

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isShowingPersonalStyleStudio = true
            } label: {
                Label("管理 / 训练个人风格模型（已生成 \(governance.personalModels.count) 个）", systemImage: "sparkles.rectangle.stack")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            if stats.totalSamples > 0 {
                Button(role: .destructive) {
                    isConfirmingClearSamples = true
                } label: {
                    Label("清空本地样本日志", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private func statPill(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(VeyoTheme.textPrimary)
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(VeyoTheme.textMuted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 7)
        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var localPolicyEndpointsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("本地策略文件 (local_policy.json)", systemImage: "lock.doc.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text("仅留本机")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
            }

            Text("云盘链接与后端配置仅存于本机沙盒并已排除系统云备份；除非你主动点击下方按钮通过 AirDrop 分享，否则绝不离开本机。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            VStack(alignment: .leading, spacing: 8) {
                endpointField(title: "个人云盘根目录 URL（可选）", placeholder: "https://...", text: $cloudDriveRootURL)
                endpointField(title: "模型分级清单 URL（Small / Medium / Large）", placeholder: "https://.../model_catalog.json", text: $modelCatalogURL)
                endpointField(title: "相机补丁包清单 URL（佳能/富士/索尼等）", placeholder: "https://.../camera_adapters.json", text: $cameraAdapterCatalogURL)
                endpointField(title: "个人模型权重同步地址（可选）", placeholder: "https://...", text: $weightSyncEndpointURL)
            }

            HStack(spacing: 10) {
                Button {
                    saveEndpoints()
                } label: {
                    Label(endpointsSavedToast ? "已保存到本机" : "保存到 local_policy.json", systemImage: endpointsSavedToast ? "checkmark.circle.fill" : "square.and.arrow.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)

                if let airDropPolicyURL {
                    ShareLink(
                        item: airDropPolicyURL,
                        subject: Text("Veyo local_policy.json"),
                        message: Text("微影本机隐私与云盘策略配置文件（仅由用户主动通过 AirDrop 分享）")
                    ) {
                        Label("AirDrop 分享", systemImage: "paperplane.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(VeyoTheme.border, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Button(role: .destructive) {
                isConfirmingResetPolicy = true
            } label: {
                Text("重置所有授权与本机链接")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red.opacity(0.9))
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private func endpointField(title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.medium))
                .foregroundStyle(VeyoTheme.textSecondary)
            TextField(placeholder, text: text)
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(VeyoTheme.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(VeyoTheme.border, lineWidth: 1)
                )
        }
    }

    // MARK: - Tab 2: Cloud Tiered Model Hub (Small / Medium / Large)

    private var cloudModelHubOverviewCard: some View {
        let installedSize = ByteCountFormatter.string(fromByteCount: governance.totalInstalledModelsBytes, countStyle: .file)
        let ramText = String(format: "%.1f GB", governance.devicePhysicalMemoryGB)
        let freeText = String(format: "%.1f GB", governance.deviceAvailableStorageGB)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("云端分级模型库", systemImage: "icloud.and.arrow.down")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text(governance.modelCatalogSourceLabel)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(VeyoTheme.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(VeyoTheme.accent.opacity(0.14), in: Capsule())
            }

            Text("根据手机内存与剩余空间按需下载小 / 中 / 大档位模型，支持随时卸载释放空间与一键本机实测跑分。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            HStack(spacing: 8) {
                statPill(title: "本机内存", value: ramText)
                statPill(title: "剩余空间", value: freeText)
                statPill(title: "已装模型", value: "\(governance.installedModels.count) 个")
                statPill(title: "已占空间", value: installedSize)
            }

            HStack(spacing: 10) {
                Button {
                    if !governance.isGranted(.cloudDriveModelHub) {
                        pendingConsentScope = .cloudDriveModelHub
                    } else {
                        Task { await governance.refreshCloudModelCatalog() }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if governance.isRefreshingModelCatalog {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise.icloud")
                        }
                        Text(governance.isGranted(.cloudDriveModelHub) ? "从个人云盘刷新清单" : "授权并连接云盘清单")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(governance.isRefreshingModelCatalog)
            }

            if let notice = governance.modelHubNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var cloudModelTierFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                tierFilterPill(title: "全部档位", isSelected: selectedTierFilter == nil) {
                    selectedTierFilter = nil
                }
                ForEach(AIModelSizeTier.allCases) { tier in
                    tierFilterPill(title: tier.badgeTitle, isSelected: selectedTierFilter == tier) {
                        selectedTierFilter = tier
                    }
                }
            }
        }
    }

    private func tierFilterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? VeyoTheme.onActivePill : VeyoTheme.textSecondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    isSelected ? VeyoTheme.activePill : VeyoTheme.controlSurface,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private var filteredCatalogModels: [CloudAIModelDescriptor] {
        guard let selectedTierFilter else { return governance.modelCatalog }
        return governance.modelCatalog.filter { $0.tier == selectedTierFilter }
    }

    private var cloudModelCardsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(filteredCatalogModels) { model in
                cloudModelCard(model)
            }
        }
    }

    private func cloudModelCard(_ model: CloudAIModelDescriptor) -> some View {
        let assess = governance.compatibility(for: model)
        let installed = governance.installedModelRecord(model.id)
        let benchmark = governance.latestBenchmarkByModelID[model.id] ?? installed?.lastBenchmark
        let isInstalling = governance.installingModelID == model.id
        let isBenchmarking = governance.benchmarkingModelID == model.id

        let ratingColor: Color = {
            switch assess.rating {
            case .recommended: return .green
            case .smooth: return VeyoTheme.accent
            case .heavy: return .orange
            case .notRecommended: return .red
            }
        }()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: model.category.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(model.isPaidTierReserved ? VeyoTheme.ratingStar : VeyoTheme.accent)
                    .frame(width: 24, height: 24)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        if installed != nil {
                            Text("已安装")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(model.subtitle)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)
                }

                Spacer(minLength: 4)

                Text(model.isPaidTierReserved ? "付费预留" : assess.rating.displayTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(model.isPaidTierReserved ? VeyoTheme.ratingStar : ratingColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((model.isPaidTierReserved ? VeyoTheme.ratingStar : ratingColor).opacity(0.15), in: Capsule())
            }

            HStack(spacing: 8) {
                telemetryChip(icon: "internaldrive", label: String(format: "%.0f MB", model.sizeMB))
                telemetryChip(icon: "memorychip", label: String(format: "≥%.0fGB · %@", model.minRAMGB, model.recommendedChip))
            }

            if !model.capabilities.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.capabilities, id: \.self) { cap in
                            Text(cap)
                                .font(.system(size: 10))
                                .foregroundStyle(VeyoTheme.textMuted)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(VeyoTheme.canvas, in: Capsule())
                        }
                    }
                }
            }

            Text(assess.summary)
                .font(.caption2)
                .foregroundStyle(VeyoTheme.textMuted)

            if let benchmark {
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.accent)
                    Text(benchmark.summary)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(VeyoTheme.textPrimary)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 8) {
                if model.isPaidTierReserved {
                    Text(model.priceTierHint ?? "未来摄影大师付费服务预留")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.ratingStar)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if installed != nil {
                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        governance.uninstallModel(id: model.id)
                    } label: {
                        Label("卸载释放空间", systemImage: "trash")
                            .font(.caption2.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                } else {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await governance.installModel(model) }
                    } label: {
                        HStack(spacing: 5) {
                            if isInstalling {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.down.circle.fill")
                            }
                            Text(isInstalling ? "安装中..." : "按需下载安装")
                        }
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(VeyoTheme.onAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isInstalling || !assess.fitsInFreeStorage)
                }

                if !model.isPaidTierReserved {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await governance.benchmarkModel(model) }
                    } label: {
                        HStack(spacing: 4) {
                            if isBenchmarking {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "speedometer")
                            }
                            Text(isBenchmarking ? "测速中" : "跑分测速")
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(VeyoTheme.border, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isBenchmarking)
                }
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(installed != nil ? Color.green.opacity(0.4) : VeyoTheme.border, lineWidth: 1)
        )
    }

    // MARK: - Tab 3: Camera & Mobile Format Adapter Packs

    private var cameraAdapterOverviewCard: some View {
        let installedSize = ByteCountFormatter.string(fromByteCount: governance.totalInstalledAdaptersBytes, countStyle: .file)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("相机与手机格式适配中心", systemImage: "camera.filters")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(VeyoTheme.textPrimary)
                Spacer()
                Text("已装 \(governance.installedCameraAdapters.count) 包 · \(installedSize)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(VeyoTheme.accent)
            }

            Text("佳能全系、Apple iOS 与主流安卓手机（OPPO / vivo / 华为 / 小米）默认内置开箱即用；其余相机品牌补丁包按需下载，保持 App 安装包轻巧。")
                .font(.caption)
                .foregroundStyle(VeyoTheme.textSecondary)

            HStack(spacing: 8) {
                Button {
                    if !governance.isGranted(.cloudDriveModelHub) {
                        pendingConsentScope = .cloudDriveModelHub
                    } else {
                        Task { await governance.refreshCameraAdapterCatalog() }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if governance.isRefreshingAdapterCatalog {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise.icloud")
                        }
                        Text("云盘刷新补丁")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(VeyoTheme.onAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(governance.isRefreshingAdapterCatalog)

                Button {
                    isImportingAdapterFile = true
                } label: {
                    Label("导入 .veyoadapter", systemImage: "square.and.arrow.down.on.square")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(VeyoTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(VeyoTheme.border, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }

            if let notice = governance.cameraAdapterNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(VeyoTheme.textSecondary)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var builtInFormatsSectionCard: some View {
        let builtIns = governance.cameraAdapterCatalog.filter { $0.isBuiltInReady }
        return VStack(alignment: .leading, spacing: 10) {
            Label("已内置原生支持（免下载）", systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(.green)

            ForEach(builtIns) { pack in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(pack.name, systemImage: pack.vendor.systemImage)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(VeyoTheme.textPrimary)
                        Spacer()
                        Text("已就绪")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }

                    Text(pack.subtitle)
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textSecondary)

                    Text("格式：\(pack.supportedExtensions.joined(separator: " · "))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(VeyoTheme.textMuted)
                }
                .padding(10)
                .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(14)
        .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(VeyoTheme.border, lineWidth: 1)
        )
    }

    private var onDemandCameraAdaptersSection: some View {
        let onDemand = governance.cameraAdapterCatalog.filter { !$0.isBuiltInReady }
        return VStack(alignment: .leading, spacing: 10) {
            Label("按需下载相机补丁包（富士 / 尼康 / 索尼 / 飞思 / 哈苏）", systemImage: "shippingbox.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(VeyoTheme.textPrimary)

            ForEach(onDemand) { pack in
                let isInstalled = governance.isCameraAdapterInstalled(pack.id)
                let isInstalling = governance.installingAdapterID == pack.id

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(pack.name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(VeyoTheme.textPrimary)
                                if isInstalled {
                                    Text("已安装")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.14), in: Capsule())
                                }
                            }
                            Text(pack.subtitle)
                                .font(.caption2)
                                .foregroundStyle(VeyoTheme.textSecondary)
                        }
                        Spacer()
                        Text(String(format: "%.1f MB", pack.sizeMB))
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(VeyoTheme.textMuted)
                    }

                    Text("支持后缀：\(pack.supportedExtensions.joined(separator: " / "))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(VeyoTheme.accent)

                    Text("色彩管道：\(pack.colorPipelines.joined(separator: " · "))")
                        .font(.caption2)
                        .foregroundStyle(VeyoTheme.textMuted)

                    HStack(spacing: 8) {
                        if isInstalled {
                            Button(role: .destructive) {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                governance.uninstallCameraAdapter(id: pack.id)
                            } label: {
                                Label("卸载释放空间", systemImage: "trash")
                                    .font(.caption2.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                            }
                            .buttonStyle(.bordered)
                            .tint(.red)

                            if let exportURL = governance.prepareCameraAdapterExportURL(id: pack.id) {
                                ShareLink(item: exportURL) {
                                    Label("分享", systemImage: "paperplane")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(VeyoTheme.textPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(VeyoTheme.controlSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task { await governance.installCameraAdapter(pack) }
                            } label: {
                                HStack(spacing: 5) {
                                    if isInstalling {
                                        ProgressView().controlSize(.mini)
                                    } else {
                                        Image(systemName: "arrow.down.circle.fill")
                                    }
                                    Text(isInstalling ? "安装中..." : "下载并启用补丁包")
                                }
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(VeyoTheme.onAccent)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(VeyoTheme.accent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(isInstalling)
                        }
                    }
                }
                .padding(14)
                .background(VeyoTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(isInstalled ? Color.green.opacity(0.4) : VeyoTheme.border, lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Helpers

    private func syncDraftEndpointsFromPolicy() {
        let cfg = governance.policy.cloudEndpoints
        cloudDriveRootURL = cfg.cloudDriveRootURL
        modelCatalogURL = cfg.modelCatalogURL
        cameraAdapterCatalogURL = cfg.cameraAdapterCatalogURL
        weightSyncEndpointURL = cfg.weightSyncEndpointURL
    }

    private func saveEndpoints() {
        let updated = LocalCloudEndpointConfig(
            cloudDriveRootURL: cloudDriveRootURL.trimmingCharacters(in: .whitespacesAndNewlines),
            modelCatalogURL: modelCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines),
            cameraAdapterCatalogURL: cameraAdapterCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines),
            weightSyncEndpointURL: weightSyncEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines),
            notes: governance.policy.cloudEndpoints.notes
        )
        governance.updateCloudEndpoints(updated)
        airDropPolicyURL = governance.prepareAirDropPolicyURL()
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        endpointsSavedToast = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.8))
            endpointsSavedToast = false
        }
    }
}
