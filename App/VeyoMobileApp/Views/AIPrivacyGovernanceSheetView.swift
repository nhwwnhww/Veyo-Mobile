import SwiftUI
import VeyoMobileCore

/// Settings & Consent Governance sheet for Veyo's P1 On-Device AI Foundation:
/// - Explicit opt-in consent toggles (first-time prompt required, zero silent uploads)
/// - Live Compute / Battery / Thermal / Lag protection status & toggles
/// - Local-only `local_policy.json` cloud drive links & AirDrop-only sharing
/// - Local Personal Style Sample statistics & one-tap purge
struct AIPrivacyGovernanceSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var governance: PersonalAIGovernanceManager

    @State private var pendingConsentScope: PrivacyConsentScope?
    @State private var cloudDriveRootURL: String = ""
    @State private var modelCatalogURL: String = ""
    @State private var cameraAdapterCatalogURL: String = ""
    @State private var weightSyncEndpointURL: String = ""
    @State private var endpointsSavedToast: Bool = false
    @State private var isConfirmingClearSamples: Bool = false
    @State private var isConfirmingResetPolicy: Bool = false
    @State private var isShowingPersonalStyleStudio: Bool = false
    @State private var airDropPolicyURL: URL?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    computeGuardCard
                    consentSectionCard
                    localDatasetCard
                    localPolicyEndpointsCard
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(VeyoTheme.canvas.ignoresSafeArea())
            .navigationTitle("AI 隐私与算力保护")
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

    // MARK: - 1. Compute & Battery Guard Card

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

    // MARK: - 2. Explicit Opt-In Consents Card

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
                                // Always require explicit confirmation before enabling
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

    // MARK: - 3. Local Personal Style Sample Collector Card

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

    // MARK: - 4. Local-Only Policy & Cloud Links (`local_policy.json`)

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
