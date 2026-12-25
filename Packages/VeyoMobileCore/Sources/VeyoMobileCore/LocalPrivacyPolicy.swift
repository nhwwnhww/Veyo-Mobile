import Foundation

/// Explicit opt-in scopes governing all on-device AI learning and optional cloud capabilities.
/// Every scope defaults to `false` (strict local-first privacy; never uploads in the background without consent).
public enum PrivacyConsentScope: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    /// Collect local before/after editing signals (histograms, sliders, scene tags, beauty/body ratios)
    /// and train personalized on-device preset weights.
    case localStyleTraining
    /// Sync lightweight personal preset weights across the user's own devices via configured cloud storage.
    case cloudWeightSync
    /// Voluntarily share anonymized personal model weights (never raw photos) to help improve the public base model.
    case anonymousBaseModelContribution
    /// Download tiered AI models (Small/Medium/Large) and camera adapter packs from cloud drive on demand.
    case cloudDriveModelHub

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .localStyleTraining:
            return "本地个性化 AI 预设训练"
        case .cloudWeightSync:
            return "个人模型权重跨端同步"
        case .anonymousBaseModelContribution:
            return "匿名贡献权重优化基础模型"
        case .cloudDriveModelHub:
            return "云盘模型库与相机补丁包"
        }
    }

    public var summary: String {
        switch self {
        case .localStyleTraining:
            return "仅在本机采集修图前后直方图、参数与美颜比例，全程离线训练你的个人调色风格，不上传任何原片。"
        case .cloudWeightSync:
            return "仅在开启后将轻量个人模型权重（通常 < 2 MB）同步至你指定的云盘，方便在手机与电脑端复用。"
        case .anonymousBaseModelContribution:
            return "仅分享脱敏后的模型参数权重（绝不包含照片与个人标识），用于迭代更通用的大众化 Base Model。"
        case .cloudDriveModelHub:
            return "允许按需从你配置的云盘链接下载小/中/大档位 AI 模型与佳能/富士/索尼等相机解码补丁包。"
        }
    }

    public var firstTimeConsentPrompt: String {
        switch self {
        case .localStyleTraining:
            return "开启后，微影将在本机空闲时记录你的修图参数变化与直方图特征，用于训练个人专属预设。所有样本仅存放在本机沙盒并排除云备份，可随时关闭或清空。"
        case .cloudWeightSync:
            return "开启后，微影仅在你主动触发或明确允许时，将轻量个人模型权重同步到你在本地策略文件中配置的云盘地址。未经允许绝不会后台自动上传。"
        case .anonymousBaseModelContribution:
            return "开启后，微影仅上传脱敏后的模型权重增量，不包含任何照片、EXIF 定位或个人身份信息。你可随时在设置中关闭。"
        case .cloudDriveModelHub:
            return "开启后，微影将根据你在本机 local_policy.json 中保存的云盘地址按需拉取模型清单与相机适配补丁包。云盘链接仅保存在本机。"
        }
    }

    /// True if this scope may perform outbound network uploads.
    public var involvesOutboundUpload: Bool {
        switch self {
        case .localStyleTraining, .cloudDriveModelHub:
            return false
        case .cloudWeightSync, .anonymousBaseModelContribution:
            return true
        }
    }
}

/// Auditable timestamped consent record stored inside `local_policy.json`.
public struct PrivacyConsentRecord: Codable, Equatable, Hashable, Sendable {
    public var granted: Bool
    public var updatedAt: Date
    public var promptedAt: Date?

    public init(granted: Bool = false, updatedAt: Date = Date(), promptedAt: Date? = nil) {
        self.granted = granted
        self.updatedAt = updatedAt
        self.promptedAt = promptedAt
    }
}

/// Local-only cloud drive & backend link configuration.
/// Strictly remains on the originating device inside `local_policy.json` unless explicitly shared by the user (e.g. AirDrop).
public struct LocalCloudEndpointConfig: Codable, Equatable, Hashable, Sendable {
    public var cloudDriveRootURL: String
    public var modelCatalogURL: String
    public var cameraAdapterCatalogURL: String
    public var weightSyncEndpointURL: String
    public var notes: String

    public static let empty = LocalCloudEndpointConfig()

    public init(
        cloudDriveRootURL: String = "",
        modelCatalogURL: String = "",
        cameraAdapterCatalogURL: String = "",
        weightSyncEndpointURL: String = "",
        notes: String = ""
    ) {
        self.cloudDriveRootURL = cloudDriveRootURL
        self.modelCatalogURL = modelCatalogURL
        self.cameraAdapterCatalogURL = cameraAdapterCatalogURL
        self.weightSyncEndpointURL = weightSyncEndpointURL
        self.notes = notes
    }

    public var hasAnyConfiguredLink: Bool {
        !cloudDriveRootURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !modelCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !cameraAdapterCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        !weightSyncEndpointURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Performance & battery protection preferences for on-device AI analysis and training.
public struct AIComputeProtectionSettings: Codable, Equatable, Hashable, Sendable {
    /// Automatically pause AI training and analysis when system Low Power Mode is enabled.
    public var autoPauseInLowPowerMode: Bool
    /// Automatically pause AI workloads when device thermal state reaches serious/critical.
    public var autoPauseOnThermalThrottle: Bool
    /// Prompt or automatically disable AI analysis when sustained UI frame drops / lag are detected.
    public var autoDisableOnSevereLag: Bool
    /// Only run full model training jobs when idle / charging (lightweight logging still obeys lag & power guards).
    public var preferIdleOrChargingForTraining: Bool

    public static let `default` = AIComputeProtectionSettings()

    public init(
        autoPauseInLowPowerMode: Bool = true,
        autoPauseOnThermalThrottle: Bool = true,
        autoDisableOnSevereLag: Bool = true,
        preferIdleOrChargingForTraining: Bool = true
    ) {
        self.autoPauseInLowPowerMode = autoPauseInLowPowerMode
        self.autoPauseOnThermalThrottle = autoPauseOnThermalThrottle
        self.autoDisableOnSevereLag = autoDisableOnSevereLag
        self.preferIdleOrChargingForTraining = preferIdleOrChargingForTraining
    }
}

/// Complete local-only privacy, consent, compute-guard, and cloud-endpoint policy document (`local_policy.json`).
public struct LocalPrivacyPolicy: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var createdAt: Date
    public var updatedAt: Date
    /// Local random UUID identifying this policy instance (never linked to Apple ID or hardware serial).
    public var localPolicyID: String
    /// Strict opt-in ledger keyed by `PrivacyConsentScope.rawValue`.
    public var consents: [String: PrivacyConsentRecord]
    /// Compute & battery guard settings.
    public var computeProtection: AIComputeProtectionSettings
    /// Cloud drive & backend links — strictly local unless user explicitly shares via AirDrop.
    public var cloudEndpoints: LocalCloudEndpointConfig
    /// Last time severe lag triggered an automatic AI safeguard disable.
    public var lastAutoDisabledForLagAt: Date?

    public init(
        schemaVersion: Int = LocalPrivacyPolicy.currentSchemaVersion,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        localPolicyID: String = UUID().uuidString,
        consents: [String: PrivacyConsentRecord] = [:],
        computeProtection: AIComputeProtectionSettings = .default,
        cloudEndpoints: LocalCloudEndpointConfig = .empty,
        lastAutoDisabledForLagAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.localPolicyID = localPolicyID
        self.consents = consents
        self.computeProtection = computeProtection
        self.cloudEndpoints = cloudEndpoints
        self.lastAutoDisabledForLagAt = lastAutoDisabledForLagAt
    }

    public func isGranted(_ scope: PrivacyConsentScope) -> Bool {
        consents[scope.rawValue]?.granted == true
    }

    public func hasBeenPrompted(_ scope: PrivacyConsentScope) -> Bool {
        consents[scope.rawValue]?.promptedAt != nil
    }

    public mutating func setConsent(_ granted: Bool, for scope: PrivacyConsentScope, at date: Date = Date()) {
        let previousPrompt = consents[scope.rawValue]?.promptedAt ?? date
        consents[scope.rawValue] = PrivacyConsentRecord(
            granted: granted,
            updatedAt: date,
            promptedAt: previousPrompt
        )
        updatedAt = date
    }

    /// Hard gate for any operation guarded by a consent scope.
    public func canPerform(_ scope: PrivacyConsentScope) -> Bool {
        isGranted(scope)
    }

    /// Hard gate specifically for outbound network uploads (never allowed silently).
    public func canUpload(scope: PrivacyConsentScope) -> Bool {
        guard scope.involvesOutboundUpload else { return false }
        return isGranted(scope)
    }
}

/// Manages persistence of `local_policy.json` strictly on-device with backup exclusion.
public final class LocalPrivacyPolicyStore: @unchecked Sendable {
    public static let filename = "local_policy.json"

    public let fileURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let baseDir: URL
        if let directoryURL {
            baseDir = directoryURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            baseDir = appSupport.appendingPathComponent("VeyoPolicy", isDirectory: true)
        }
        self.fileURL = baseDir.appendingPathComponent(Self.filename, isDirectory: false)
    }

    public func load() -> LocalPrivacyPolicy {
        lock.lock()
        defer { lock.unlock() }

        guard fileManager.fileExists(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return LocalPrivacyPolicy()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode(LocalPrivacyPolicy.self, from: data) {
            return decoded
        }
        return LocalPrivacyPolicy()
    }

    @discardableResult
    public func save(_ policy: LocalPrivacyPolicy) throws -> URL {
        lock.lock()
        defer { lock.unlock() }

        var mutablePolicy = policy
        mutablePolicy.updatedAt = Date()

        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(mutablePolicy)
        try data.write(to: fileURL, options: [.atomic])

        // Ensure local_policy.json is never silently backed up to iCloud/iTunes.
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableURL = fileURL
        try? mutableURL.setResourceValues(resourceValues)

        return fileURL
    }

    /// Writes a temporary copy of `local_policy.json` solely when the user explicitly requests
    /// sharing via AirDrop or the system share sheet.
    public func prepareTemporaryAirDropExportURL() throws -> URL {
        let current = load()
        _ = try save(current)
        let exportURL = fileManager.temporaryDirectory
            .appendingPathComponent("Veyo_local_policy.json", isDirectory: false)
        if fileManager.fileExists(atPath: exportURL.path) {
            try? fileManager.removeItem(at: exportURL)
        }
        try fileManager.copyItem(at: fileURL, to: exportURL)
        return exportURL
    }

    public func resetPolicy() throws -> LocalPrivacyPolicy {
        let fresh = LocalPrivacyPolicy()
        try save(fresh)
        return fresh
    }
}
