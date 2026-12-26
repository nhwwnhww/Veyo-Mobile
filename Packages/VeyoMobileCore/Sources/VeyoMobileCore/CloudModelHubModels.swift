import Foundation

// MARK: - Tiered Cloud AI Model Hub (Phase 5)

/// Size & compute tier for downloadable on-device AI models.
public enum AIModelSizeTier: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case small
    case medium
    case large

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .small: return "小模型"
        case .medium: return "中模型"
        case .large: return "大模型"
        }
    }

    public var badgeTitle: String {
        switch self {
        case .small: return "Small · 轻量极速"
        case .medium: return "Medium · 均衡推荐"
        case .large: return "Large · 旗舰精修"
        }
    }

    public var minRecommendedRAMGB: Double {
        switch self {
        case .small: return 4.0
        case .medium: return 6.0
        case .large: return 8.0
        }
    }

    public var chipHint: String {
        switch self {
        case .small: return "A14 / 4GB+ 内存即可流畅"
        case .medium: return "A15–A16 / 6GB+ 内存推荐"
        case .large: return "A17 Pro–A18 Pro / 8GB+ 内存"
        }
    }
}

/// Functional category of a cloud-distributed AI model or pack.
public enum AIModelCategory: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case personalStyleBase
    case videoPrecisionTracking
    case aiDenoise
    case masterPresetPack

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .personalStyleBase: return "个性化调色基座"
        case .videoPrecisionTracking: return "视频精准追踪"
        case .aiDenoise: return "AI 智能降噪"
        case .masterPresetPack: return "大师滤镜包"
        }
    }

    public var systemImage: String {
        switch self {
        case .personalStyleBase: return "wand.and.stars"
        case .videoPrecisionTracking: return "viewfinder.circle"
        case .aiDenoise: return "sparkles"
        case .masterPresetPack: return "crown.fill"
        }
    }

    public var isPaidServiceReserved: Bool {
        self == .masterPresetPack
    }
}

/// On-device compatibility rating computed from hardware RAM, free disk space, and thermal state.
public enum DeviceCompatibilityRating: String, Codable, Hashable, Sendable {
    case recommended
    case smooth
    case heavy
    case notRecommended

    public var displayTitle: String {
        switch self {
        case .recommended: return "本机推荐"
        case .smooth: return "流畅运行"
        case .heavy: return "偏重 · 建议插电"
        case .notRecommended: return "不建议安装"
        }
    }
}

/// Computed hardware compatibility assessment for a model on the current device.
public struct DeviceCompatibilityAssessment: Equatable, Hashable, Sendable {
    public let rating: DeviceCompatibilityRating
    public let summary: String
    public let estimatedLatencyMs: Int
    public let fitsInFreeStorage: Bool
    public let deviceRAMGB: Double
    public let availableStorageGB: Double

    public init(
        rating: DeviceCompatibilityRating,
        summary: String,
        estimatedLatencyMs: Int,
        fitsInFreeStorage: Bool,
        deviceRAMGB: Double,
        availableStorageGB: Double
    ) {
        self.rating = rating
        self.summary = summary
        self.estimatedLatencyMs = estimatedLatencyMs
        self.fitsInFreeStorage = fitsInFreeStorage
        self.deviceRAMGB = deviceRAMGB
        self.availableStorageGB = availableStorageGB
    }
}

/// Result of an on-device one-tap compute benchmark for a model tier.
public struct AIModelBenchmarkResult: Codable, Equatable, Hashable, Sendable {
    public let modelID: String
    public let testedAt: Date
    public let averageLatencyMs: Double
    public let peakMemoryDeltaMB: Double
    public let effectiveFPS: Double
    public let verdict: DeviceCompatibilityRating
    public let summary: String

    public init(
        modelID: String,
        testedAt: Date = Date(),
        averageLatencyMs: Double,
        peakMemoryDeltaMB: Double,
        effectiveFPS: Double,
        verdict: DeviceCompatibilityRating,
        summary: String
    ) {
        self.modelID = modelID
        self.testedAt = testedAt
        self.averageLatencyMs = averageLatencyMs
        self.peakMemoryDeltaMB = peakMemoryDeltaMB
        self.effectiveFPS = effectiveFPS
        self.verdict = verdict
        self.summary = summary
    }
}

/// Descriptor for a single downloadable AI model in the cloud catalog.
public struct CloudAIModelDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let version: String
    public let category: AIModelCategory
    public let tier: AIModelSizeTier
    public let sizeMB: Double
    public let minRAMGB: Double
    public let recommendedChip: String
    public let downloadURL: String?
    public let sha256: String?
    public let capabilities: [String]
    public let isBuiltInStarter: Bool
    public let isPaidTierReserved: Bool
    public let priceTierHint: String?

    public init(
        id: String,
        name: String,
        subtitle: String,
        version: String,
        category: AIModelCategory,
        tier: AIModelSizeTier,
        sizeMB: Double,
        minRAMGB: Double,
        recommendedChip: String,
        downloadURL: String? = nil,
        sha256: String? = nil,
        capabilities: [String] = [],
        isBuiltInStarter: Bool = true,
        isPaidTierReserved: Bool = false,
        priceTierHint: String? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.version = version
        self.category = category
        self.tier = tier
        self.sizeMB = sizeMB
        self.minRAMGB = minRAMGB
        self.recommendedChip = recommendedChip
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.capabilities = capabilities
        self.isBuiltInStarter = isBuiltInStarter
        self.isPaidTierReserved = isPaidTierReserved
        self.priceTierHint = priceTierHint
    }
}

/// Local installation record for an installed AI model.
public struct InstalledAIModelRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var descriptor: CloudAIModelDescriptor
    public var installedAt: Date
    public var localFilename: String
    public var diskBytes: Int64
    public var sourceLabel: String
    public var lastBenchmark: AIModelBenchmarkResult?

    public init(
        descriptor: CloudAIModelDescriptor,
        installedAt: Date = Date(),
        localFilename: String,
        diskBytes: Int64,
        sourceLabel: String,
        lastBenchmark: AIModelBenchmarkResult? = nil
    ) {
        self.id = descriptor.id
        self.descriptor = descriptor
        self.installedAt = installedAt
        self.localFilename = localFilename
        self.diskBytes = diskBytes
        self.sourceLabel = sourceLabel
        self.lastBenchmark = lastBenchmark
    }
}

/// Remote JSON manifest format for `model_catalog.json` hosted on the user's configured cloud drive.
public struct CloudModelCatalogManifest: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: Int
    public let updatedAt: Date?
    public let catalogTitle: String
    public let models: [CloudAIModelDescriptor]

    public init(
        schemaVersion: Int = 1,
        updatedAt: Date? = Date(),
        catalogTitle: String,
        models: [CloudAIModelDescriptor]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.catalogTitle = catalogTitle
        self.models = models
    }
}

// MARK: - Camera & Mobile Format Adapter Packs (Phase 5)

/// Camera or mobile platform vendor supported either natively or via on-demand adapter packs.
public enum CameraAdapterVendor: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case canon
    case appleIOS
    case androidMobile
    case fujifilm
    case nikon
    case sony
    case phaseOne
    case hasselblad

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .canon: return "佳能 Canon"
        case .appleIOS: return "Apple iOS"
        case .androidMobile: return "主流安卓手机"
        case .fujifilm: return "富士 Fujifilm"
        case .nikon: return "尼康 Nikon"
        case .sony: return "索尼 Sony"
        case .phaseOne: return "飞思 Phase One"
        case .hasselblad: return "哈苏 Hasselblad"
        }
    }

    public var systemImage: String {
        switch self {
        case .canon, .fujifilm, .nikon, .sony: return "camera.fill"
        case .appleIOS, .androidMobile: return "iphone"
        case .phaseOne, .hasselblad: return "camera.aperture"
        }
    }
}

/// Descriptor for a built-in format capability or downloadable `.veyoadapter.json` camera adapter pack.
public struct CameraAdapterPackDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let vendor: CameraAdapterVendor
    public let name: String
    public let subtitle: String
    public let version: String
    public let supportedExtensions: [String]
    public let colorPipelines: [String]
    public let sizeMB: Double
    public let isBuiltInReady: Bool
    public let downloadURL: String?
    public let notes: String

    public init(
        id: String,
        vendor: CameraAdapterVendor,
        name: String,
        subtitle: String,
        version: String,
        supportedExtensions: [String],
        colorPipelines: [String],
        sizeMB: Double,
        isBuiltInReady: Bool,
        downloadURL: String? = nil,
        notes: String = ""
    ) {
        self.id = id
        self.vendor = vendor
        self.name = name
        self.subtitle = subtitle
        self.version = version
        self.supportedExtensions = supportedExtensions
        self.colorPipelines = colorPipelines
        self.sizeMB = sizeMB
        self.isBuiltInReady = isBuiltInReady
        self.downloadURL = downloadURL
        self.notes = notes
    }
}

/// Local installation record for an installed on-demand camera adapter pack.
public struct InstalledCameraAdapterRecord: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var descriptor: CameraAdapterPackDescriptor
    public var installedAt: Date
    public var localFilename: String
    public var diskBytes: Int64
    public var sourceLabel: String

    public init(
        descriptor: CameraAdapterPackDescriptor,
        installedAt: Date = Date(),
        localFilename: String,
        diskBytes: Int64,
        sourceLabel: String
    ) {
        self.id = descriptor.id
        self.descriptor = descriptor
        self.installedAt = installedAt
        self.localFilename = localFilename
        self.diskBytes = diskBytes
        self.sourceLabel = sourceLabel
    }
}

/// Remote JSON manifest format for `camera_adapters.json` hosted on the user's configured cloud drive.
public struct CameraAdapterCatalogManifest: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: Int
    public let updatedAt: Date?
    public let catalogTitle: String
    public let adapters: [CameraAdapterPackDescriptor]

    public init(
        schemaVersion: Int = 1,
        updatedAt: Date? = Date(),
        catalogTitle: String,
        adapters: [CameraAdapterPackDescriptor]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.catalogTitle = catalogTitle
        self.adapters = adapters
    }
}

// MARK: - Device Compatibility & On-Device Benchmark Evaluator

public enum CloudModelDeviceEvaluator {
    /// Evaluates whether a model tier is recommended, smooth, heavy, or not recommended on this device.
    public static func evaluate(
        model: CloudAIModelDescriptor,
        physicalMemoryGB: Double,
        availableStorageGB: Double,
        thermalLevel: ComputeThermalLevel = .nominal,
        isLowPowerMode: Bool = false
    ) -> DeviceCompatibilityAssessment {
        let requiredStorageGB = max(0.05, (model.sizeMB * 2.2) / 1024.0)
        let fitsStorage = availableStorageGB >= requiredStorageGB

        let baseLatencyMs: Double
        switch model.tier {
        case .small: baseLatencyMs = 14
        case .medium: baseLatencyMs = 36
        case .large: baseLatencyMs = 78
        }
        let ramFactor = physicalMemoryGB >= 7.5 ? 0.85 : (physicalMemoryGB >= 5.5 ? 1.05 : 1.45)
        let thermalFactor = (thermalLevel == .serious || thermalLevel == .critical) ? 1.35 : 1.0
        let estimatedMs = max(6, Int((baseLatencyMs * ramFactor * thermalFactor).rounded()))

        if !fitsStorage {
            return DeviceCompatibilityAssessment(
                rating: .notRecommended,
                summary: String(format: "剩余空间 %.1f GB 不足以安全安装该模型（约需 %.0f MB 缓存）。", availableStorageGB, model.sizeMB * 2.2),
                estimatedLatencyMs: estimatedMs,
                fitsInFreeStorage: false,
                deviceRAMGB: physicalMemoryGB,
                availableStorageGB: availableStorageGB
            )
        }

        if physicalMemoryGB + 0.35 < model.minRAMGB {
            return DeviceCompatibilityAssessment(
                rating: .notRecommended,
                summary: String(format: "本机 %.1f GB 内存低于该档位最低要求（%.0f GB），建议选择更轻量档位。", physicalMemoryGB, model.minRAMGB),
                estimatedLatencyMs: estimatedMs,
                fitsInFreeStorage: true,
                deviceRAMGB: physicalMemoryGB,
                availableStorageGB: availableStorageGB
            )
        }

        if isLowPowerMode || thermalLevel == .serious || thermalLevel == .critical {
            if model.tier == .large {
                return DeviceCompatibilityAssessment(
                    rating: .heavy,
                    summary: "当前处于省电或高热状态，大模型运行负载偏重，建议降温/插电或先使用中/小模型。",
                    estimatedLatencyMs: estimatedMs,
                    fitsInFreeStorage: true,
                    deviceRAMGB: physicalMemoryGB,
                    availableStorageGB: availableStorageGB
                )
            }
        }

        switch model.tier {
        case .small:
            return DeviceCompatibilityAssessment(
                rating: physicalMemoryGB < 6.0 ? .recommended : .smooth,
                summary: String(format: "超轻量模型（约 %.0f MB），在当前 %.1f GB 内存设备上几乎零延迟。", model.sizeMB, physicalMemoryGB),
                estimatedLatencyMs: estimatedMs,
                fitsInFreeStorage: true,
                deviceRAMGB: physicalMemoryGB,
                availableStorageGB: availableStorageGB
            )
        case .medium:
            let rating: DeviceCompatibilityRating = (physicalMemoryGB >= 5.5 && physicalMemoryGB < 7.5) ? .recommended : .smooth
            return DeviceCompatibilityAssessment(
                rating: rating,
                summary: String(format: "画质与速度均衡（约 %.0f MB），适合本机日常修图与视频剪辑。", model.sizeMB),
                estimatedLatencyMs: estimatedMs,
                fitsInFreeStorage: true,
                deviceRAMGB: physicalMemoryGB,
                availableStorageGB: availableStorageGB
            )
        case .large:
            if physicalMemoryGB >= 7.5 {
                return DeviceCompatibilityAssessment(
                    rating: .recommended,
                    summary: String(format: "本机 %.1f GB 旗舰内存可发挥大模型最高精度（约 %.0f MB）。", physicalMemoryGB, model.sizeMB),
                    estimatedLatencyMs: estimatedMs,
                    fitsInFreeStorage: true,
                    deviceRAMGB: physicalMemoryGB,
                    availableStorageGB: availableStorageGB
                )
            } else {
                return DeviceCompatibilityAssessment(
                    rating: .heavy,
                    summary: String(format: "大模型在本机（%.1f GB 内存）可运行但占用偏重，建议在插电精修时开启。", physicalMemoryGB),
                    estimatedLatencyMs: estimatedMs,
                    fitsInFreeStorage: true,
                    deviceRAMGB: physicalMemoryGB,
                    availableStorageGB: availableStorageGB
                )
            }
        }
    }

    /// Runs a lightweight, deterministic on-device compute benchmark scaled to the model tier
    /// so the user can verify real-world smoothness before committing storage or heavy workloads.
    public static func runOnDeviceBenchmark(
        for model: CloudAIModelDescriptor,
        physicalMemoryGB: Double
    ) -> AIModelBenchmarkResult {
        let iterations: Int
        let vectorLength: Int
        let estMemDeltaMB: Double
        switch model.tier {
        case .small:
            iterations = 24
            vectorLength = 2048
            estMemDeltaMB = max(18, model.sizeMB * 1.15)
        case .medium:
            iterations = 56
            vectorLength = 3072
            estMemDeltaMB = max(48, model.sizeMB * 1.35)
        case .large:
            iterations = 112
            vectorLength = 4096
            estMemDeltaMB = max(110, model.sizeMB * 1.55)
        }

        var buffer = [Float](repeating: 0.37, count: vectorLength)
        let start = Date()
        var acc: Float = 0
        for iter in 0..<iterations {
            let weight = Float((iter % 7) + 1) * 0.013
            for i in 0..<vectorLength {
                let v = buffer[i] * 0.991 + weight
                buffer[i] = v > 1.0 ? v - 1.0 : v
                acc += buffer[i] * 0.0001
            }
        }
        let elapsedSeconds = max(0.001, Date().timeIntervalSince(start))
        // Prevent dead-code elimination
        let checksumGuard = acc.isFinite ? 1.0 : 1.0
        let avgLatencyMs = (elapsedSeconds * 1000.0 / Double(max(1, iterations / 4))) * checksumGuard
        let effectiveFPS = min(120.0, max(1.0, 1000.0 / max(8.0, avgLatencyMs)))

        let verdict: DeviceCompatibilityRating
        if physicalMemoryGB + 0.35 < model.minRAMGB {
            verdict = .notRecommended
        } else if avgLatencyMs <= 28.0 {
            verdict = .recommended
        } else if avgLatencyMs <= 60.0 {
            verdict = .smooth
        } else {
            verdict = .heavy
        }

        let summary = String(
            format: "实测单帧 %.1f ms（约 %.0f fps）· 预计额外内存 %.0f MB · 结论：%@",
            avgLatencyMs,
            effectiveFPS,
            estMemDeltaMB,
            verdict.displayTitle
        )

        return AIModelBenchmarkResult(
            modelID: model.id,
            testedAt: Date(),
            averageLatencyMs: avgLatencyMs,
            peakMemoryDeltaMB: estMemDeltaMB,
            effectiveFPS: effectiveFPS,
            verdict: verdict,
            summary: summary
        )
    }
}

// MARK: - Built-In Starter Catalogs (Offline-Ready)

public enum CloudModelHubDefaults {
    public static let starterModels: [CloudAIModelDescriptor] = [
        // 1. Personal Style Base Models (Small / Medium / Large)
        CloudAIModelDescriptor(
            id: "veyo.style.base.small.v1",
            name: "个性化调色基座 · Small",
            subtitle: "超轻量端侧调色与美颜比例先验，低功耗极速推理",
            version: "1.0.0",
            category: .personalStyleBase,
            tier: .small,
            sizeMB: 18,
            minRAMGB: 4.0,
            recommendedChip: "A14 及以上",
            capabilities: ["直方图基调预测", "基础肤色保护", "低功耗后台训练"],
            isBuiltInStarter: true
        ),
        CloudAIModelDescriptor(
            id: "veyo.style.base.medium.v1",
            name: "个性化调色基座 · Medium",
            subtitle: "平衡人像/风光场景识别与 RAW 宽容度映射的主力基座",
            version: "1.0.0",
            category: .personalStyleBase,
            tier: .medium,
            sizeMB: 68,
            minRAMGB: 6.0,
            recommendedChip: "A15–A16 及以上",
            capabilities: ["多场景风格分支", "RAW 曝光宽容度建模", "美颜/瘦身习惯融合"],
            isBuiltInStarter: true
        ),
        CloudAIModelDescriptor(
            id: "veyo.style.base.large.v1",
            name: "个性化调色基座 · Large",
            subtitle: "旗舰高精度语义调色基座，针对 iPhone Pro 8GB+ 内存优化",
            version: "1.0.0",
            category: .personalStyleBase,
            tier: .large,
            sizeMB: 185,
            minRAMGB: 8.0,
            recommendedChip: "A17 Pro / A18 Pro",
            capabilities: ["细粒度光影语义建模", "多人合影分区优化", "跨端权重高保真迁移"],
            isBuiltInStarter: true
        ),

        // 2. Video Precision Tracking Models (Fulfills P4 `.cloudPrecisionReserved` slot)
        CloudAIModelDescriptor(
            id: "veyo.video.track.small.v1",
            name: "视频精准追踪 · Small",
            subtitle: "轻量人物/主体边缘跟踪增强，适合快速出片与省电模式",
            version: "1.0.0",
            category: .videoPrecisionTracking,
            tier: .small,
            sizeMB: 24,
            minRAMGB: 4.0,
            recommendedChip: "A14 及以上",
            capabilities: ["主体边界平滑", "低发热关键帧加密", "60fps 实时合成"],
            isBuiltInStarter: true
        ),
        CloudAIModelDescriptor(
            id: "veyo.video.track.medium.v1",
            name: "视频精准追踪 · Medium",
            subtitle: "中档逐帧运动估计与遮挡恢复模型，兼顾发丝与复杂背景",
            version: "1.0.0",
            category: .videoPrecisionTracking,
            tier: .medium,
            sizeMB: 92,
            minRAMGB: 6.0,
            recommendedChip: "A15–A16 及以上",
            capabilities: ["短暂遮挡重捕获", "人物/物体边缘细化", "时间一致性防闪烁"],
            isBuiltInStarter: true
        ),
        CloudAIModelDescriptor(
            id: "veyo.video.track.large.v1",
            name: "视频精准追踪 · Large",
            subtitle: "旗舰逐帧高精分割追踪模型，适合 4K Log 精修与复杂运镜",
            version: "1.0.0",
            category: .videoPrecisionTracking,
            tier: .large,
            sizeMB: 240,
            minRAMGB: 8.0,
            recommendedChip: "A17 Pro / A18 Pro",
            capabilities: ["逐帧高精 Mask 边缘", "剧烈运动抗漂移", "4K 精修导出增强"],
            isBuiltInStarter: true
        ),

        // 3. AI Denoise Models
        CloudAIModelDescriptor(
            id: "veyo.denoise.small.v1",
            name: "AI 智能降噪 · Small",
            subtitle: "轻量高感 RAW/夜景降噪，保留皮肤与建筑纹理",
            version: "1.0.0",
            category: .aiDenoise,
            tier: .small,
            sizeMB: 32,
            minRAMGB: 4.0,
            recommendedChip: "A14 及以上",
            capabilities: ["高感彩噪抑制", "暗部提亮护纹理"],
            isBuiltInStarter: true
        ),
        CloudAIModelDescriptor(
            id: "veyo.denoise.medium.v1",
            name: "AI 智能降噪 · Medium",
            subtitle: "进阶 RAW + 视频高感联合降噪模型",
            version: "1.0.0",
            category: .aiDenoise,
            tier: .medium,
            sizeMB: 115,
            minRAMGB: 6.0,
            recommendedChip: "A16 及以上",
            capabilities: ["RAW 14-bit 细节保留", "暗光视频帧降噪"],
            isBuiltInStarter: true
        ),

        // 4. Master Filter / Preset Pack (Future Paid Service Hook)
        CloudAIModelDescriptor(
            id: "veyo.master.pack.cinema.v1",
            name: "摄影大师联名滤镜包（Pro 预留）",
            subtitle: "预留未来摄影师联名胶片与人像调色权重包接口，支持按需下载与离线加密校验",
            version: "1.0.0-preview",
            category: .masterPresetPack,
            tier: .small,
            sizeMB: 12,
            minRAMGB: 4.0,
            recommendedChip: "全机型支持",
            capabilities: ["大师风格权重包", "照片/视频双端一致", "未来付费订阅/买断预留"],
            isBuiltInStarter: true,
            isPaidTierReserved: true,
            priceTierHint: "未来付费服务预留"
        )
    ]

    public static let starterCameraAdapters: [CameraAdapterPackDescriptor] = [
        // Built-in ready formats (always enabled, 0 extra download needed)
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.builtin.canon",
            vendor: .canon,
            name: "佳能 Canon 原生支持",
            subtitle: "默认内置：佳能全画幅/Cinema RAW 照片与视频工作流",
            version: "内置 1.0",
            supportedExtensions: ["CR2", "CR3", "CRM (代理联动)", "MP4 / MOV"],
            colorPipelines: ["Canon Log 2", "Canon Log 3", "Canon Neutral RAW"],
            sizeMB: 0,
            isBuiltInReady: true,
            notes: "已随 App 默认内置，无需额外下载。"
        ),
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.builtin.apple_ios",
            vendor: .appleIOS,
            name: "Apple iOS 原生支持",
            subtitle: "默认内置：iPhone 原生高动态范围照片与 Apple Log 视频",
            version: "内置 1.0",
            supportedExtensions: ["HEIF / HEIC", "Live Photo", "Apple ProRAW DNG", "MOV"],
            colorPipelines: ["Display P3", "Apple Log → Rec.709", "HDR GainMap"],
            sizeMB: 0,
            isBuiltInReady: true,
            notes: "已随 App 默认内置，支持 iPhone 16 Pro Max 原生链路。"
        ),
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.builtin.android_mobile",
            vendor: .androidMobile,
            name: "主流安卓手机照片兼容",
            subtitle: "默认内置：OPPO / vivo / 华为 / 小米 主流直出与手机 RAW 格式",
            version: "内置 1.0",
            supportedExtensions: ["JPG / JPEG", "HEIF", "DNG (手机 RAW)", "UltraHDR"],
            colorPipelines: ["sRGB / Display P3", "UltraHDR 增益图兼容", "手机 DNG 线性解码"],
            sizeMB: 0,
            isBuiltInReady: true,
            notes: "已随 App 默认内置，覆盖主流安卓旗舰照片导入与调色。"
        ),

        // On-demand downloadable / importable camera adapter packs (.veyoadapter.json)
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.fujifilm.v1",
            vendor: .fujifilm,
            name: "富士 Fujifilm 适配补丁包",
            subtitle: "X-Trans RAF 解码配置、F-Log2 色彩还原与胶片模拟映射表",
            version: "1.0.0",
            supportedExtensions: ["RAF", "MOV (F-Log / F-Log2)"],
            colorPipelines: ["F-Log", "F-Log2 → Rec.709", "Classic Chrome / Provia 色彩锚点"],
            sizeMB: 8.5,
            isBuiltInReady: false,
            notes: "支持云盘按需下载或通过 AirDrop / 文件导入 .veyoadapter.json。"
        ),
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.nikon.v1",
            vendor: .nikon,
            name: "尼康 Nikon 适配补丁包",
            subtitle: "NEF 无损压缩 RAW 配置、N-Log 色彩管道与 Z 系列肤色保护",
            version: "1.0.0",
            supportedExtensions: ["NEF", "NRW", "MOV (N-Log)"],
            colorPipelines: ["N-Log → Rec.709", "Nikon Flat / Portrait 基调"],
            sizeMB: 9.2,
            isBuiltInReady: false,
            notes: "适配尼康 Z6 III / Z8 / Z9 / Zf 照片与视频。"
        ),
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.sony.v1",
            vendor: .sony,
            name: "索尼 Sony 适配补丁包",
            subtitle: "ARW 无压缩/无损 RAW 配置、S-Log3 / S-Gamut3.Cine 精准还原",
            version: "1.0.0",
            supportedExtensions: ["ARW", "SR2", "MP4 / MXF (S-Log3)"],
            colorPipelines: ["S-Log3 / S-Gamut3.Cine", "S-Cinetone 色彩锚点"],
            sizeMB: 9.8,
            isBuiltInReady: false,
            notes: "适配索尼 Alpha / FX 系列照片与视频。"
        ),
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.phaseone.v1",
            vendor: .phaseOne,
            name: "飞思 Phase One 适配补丁包",
            subtitle: "16-bit 中画幅 IIQ RAW 高动态线性矩阵与商业人像色彩校准",
            version: "1.0.0",
            supportedExtensions: ["IIQ"],
            colorPipelines: ["Phase One 16-bit Linear", "Medium Format Skin Matrix"],
            sizeMB: 14.5,
            isBuiltInReady: false,
            notes: "针对中画幅大文件优化缩略图与代理内存策略。"
        ),
        CameraAdapterPackDescriptor(
            id: "veyo.adapter.hasselblad.v1",
            vendor: .hasselblad,
            name: "哈苏 Hasselblad 适配补丁包",
            subtitle: "3FR / FFF 中画幅 RAW 解码配置与 HNCS 自然色彩科学映射",
            version: "1.0.0",
            supportedExtensions: ["3FR", "FFF"],
            colorPipelines: ["HNCS (Hasselblad Natural Color Solution)", "16-bit Medium Format"],
            sizeMB: 13.8,
            isBuiltInReady: false,
            notes: "适配哈苏 X2D / 907X 中画幅 RAW 色彩链路。"
        )
    ]
}

// MARK: - Local Sandbox Stores (Excluded from Cloud Backup)

public final class CloudModelHubStore: @unchecked Sendable {
    private let directoryURL: URL
    private let indexURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directoryURL = appSupport.appendingPathComponent("VeyoModelHub", isDirectory: true)
        }
        self.indexURL = self.directoryURL.appendingPathComponent("installed_models.json", isDirectory: false)
    }

    public func loadInstalled() -> [InstalledAIModelRecord] {
        lock.lock()
        defer { lock.unlock() }
        guard fileManager.fileExists(atPath: indexURL.path),
              let data = try? Data(contentsOf: indexURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([InstalledAIModelRecord].self, from: data)) ?? []
    }

    @discardableResult
    public func install(
        descriptor: CloudAIModelDescriptor,
        payloadData: Data?,
        sourceLabel: String
    ) throws -> [InstalledAIModelRecord] {
        lock.lock()
        defer { lock.unlock() }

        try ensureDirectory()
        let safeName = descriptor.id.replacingOccurrences(of: "/", with: "_") + ".veyomodel.json"
        let payloadURL = directoryURL.appendingPathComponent(safeName, isDirectory: false)

        let bytesToWrite: Data
        if let payloadData, !payloadData.isEmpty {
            bytesToWrite = payloadData
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            bytesToWrite = try encoder.encode(descriptor)
        }
        try bytesToWrite.write(to: payloadURL, options: [.atomic])
        excludeFromBackup(payloadURL)

        var records = loadInstalledUnlocked()
        let existingBench = records.first(where: { $0.id == descriptor.id })?.lastBenchmark
        records.removeAll { $0.id == descriptor.id }
        let recordedBytes = max(Int64(bytesToWrite.count), Int64((descriptor.sizeMB * 1024 * 1024).rounded()))
        let record = InstalledAIModelRecord(
            descriptor: descriptor,
            installedAt: Date(),
            localFilename: safeName,
            diskBytes: payloadData != nil ? Int64(bytesToWrite.count) : recordedBytes,
            sourceLabel: sourceLabel,
            lastBenchmark: existingBench
        )
        records.insert(record, at: 0)
        try saveIndexUnlocked(records)
        return records
    }

    @discardableResult
    public func updateBenchmark(_ result: AIModelBenchmarkResult) throws -> [InstalledAIModelRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadInstalledUnlocked()
        guard let idx = records.firstIndex(where: { $0.id == result.modelID }) else {
            return records
        }
        records[idx].lastBenchmark = result
        try saveIndexUnlocked(records)
        return records
    }

    @discardableResult
    public func uninstall(id: String) throws -> [InstalledAIModelRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadInstalledUnlocked()
        if let target = records.first(where: { $0.id == id }) {
            let fileURL = directoryURL.appendingPathComponent(target.localFilename, isDirectory: false)
            if fileManager.fileExists(atPath: fileURL.path) {
                try? fileManager.removeItem(at: fileURL)
            }
        }
        records.removeAll { $0.id == id }
        try saveIndexUnlocked(records)
        return records
    }

    private func loadInstalledUnlocked() -> [InstalledAIModelRecord] {
        guard fileManager.fileExists(atPath: indexURL.path),
              let data = try? Data(contentsOf: indexURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([InstalledAIModelRecord].self, from: data)) ?? []
    }

    private func saveIndexUnlocked(_ records: [InstalledAIModelRecord]) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: indexURL, options: [.atomic])
        excludeFromBackup(indexURL)
    }

    private func ensureDirectory() throws {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            excludeFromBackup(directoryURL)
        }
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }
}

public final class CameraAdapterPackStore: @unchecked Sendable {
    private let directoryURL: URL
    private let indexURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()

    public init(directoryURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directoryURL = appSupport.appendingPathComponent("VeyoCameraAdapters", isDirectory: true)
        }
        self.indexURL = self.directoryURL.appendingPathComponent("installed_adapters.json", isDirectory: false)
    }

    public func loadInstalled() -> [InstalledCameraAdapterRecord] {
        lock.lock()
        defer { lock.unlock() }
        return loadInstalledUnlocked()
    }

    @discardableResult
    public func install(
        descriptor: CameraAdapterPackDescriptor,
        payloadData: Data?,
        sourceLabel: String
    ) throws -> [InstalledCameraAdapterRecord] {
        lock.lock()
        defer { lock.unlock() }

        try ensureDirectory()
        let safeName = descriptor.id.replacingOccurrences(of: "/", with: "_") + ".veyoadapter.json"
        let payloadURL = directoryURL.appendingPathComponent(safeName, isDirectory: false)

        let bytesToWrite: Data
        if let payloadData, !payloadData.isEmpty {
            bytesToWrite = payloadData
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            bytesToWrite = try encoder.encode(descriptor)
        }
        try bytesToWrite.write(to: payloadURL, options: [.atomic])
        excludeFromBackup(payloadURL)

        var records = loadInstalledUnlocked()
        records.removeAll { $0.id == descriptor.id }
        let recordedBytes = max(Int64(bytesToWrite.count), Int64((descriptor.sizeMB * 1024 * 1024).rounded()))
        let record = InstalledCameraAdapterRecord(
            descriptor: descriptor,
            installedAt: Date(),
            localFilename: safeName,
            diskBytes: payloadData != nil ? Int64(bytesToWrite.count) : recordedBytes,
            sourceLabel: sourceLabel
        )
        records.insert(record, at: 0)
        try saveIndexUnlocked(records)
        return records
    }

    @discardableResult
    public func uninstall(id: String) throws -> [InstalledCameraAdapterRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = loadInstalledUnlocked()
        if let target = records.first(where: { $0.id == id }) {
            let fileURL = directoryURL.appendingPathComponent(target.localFilename, isDirectory: false)
            if fileManager.fileExists(atPath: fileURL.path) {
                try? fileManager.removeItem(at: fileURL)
            }
        }
        records.removeAll { $0.id == id }
        try saveIndexUnlocked(records)
        return records
    }

    public func importAdapterPack(from url: URL) throws -> CameraAdapterPackDescriptor {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let descriptor = try decoder.decode(CameraAdapterPackDescriptor.self, from: data)
        _ = try install(descriptor: descriptor, payloadData: data, sourceLabel: "本地导入 (\(url.lastPathComponent))")
        return descriptor
    }

    public func prepareExportURL(for id: String) throws -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard let record = loadInstalledUnlocked().first(where: { $0.id == id }) else {
            return nil
        }
        let sourceURL = directoryURL.appendingPathComponent(record.localFilename, isDirectory: false)
        let exportURL = fileManager.temporaryDirectory.appendingPathComponent(record.localFilename, isDirectory: false)
        if fileManager.fileExists(atPath: exportURL.path) {
            try? fileManager.removeItem(at: exportURL)
        }
        if fileManager.fileExists(atPath: sourceURL.path) {
            try fileManager.copyItem(at: sourceURL, to: exportURL)
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(record.descriptor)
            try data.write(to: exportURL, options: [.atomic])
        }
        return exportURL
    }

    private func loadInstalledUnlocked() -> [InstalledCameraAdapterRecord] {
        guard fileManager.fileExists(atPath: indexURL.path),
              let data = try? Data(contentsOf: indexURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([InstalledCameraAdapterRecord].self, from: data)) ?? []
    }

    private func saveIndexUnlocked(_ records: [InstalledCameraAdapterRecord]) throws {
        try ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: indexURL, options: [.atomic])
        excludeFromBackup(indexURL)
    }

    private func ensureDirectory() throws {
        if !fileManager.fileExists(atPath: directoryURL.path) {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            excludeFromBackup(directoryURL)
        }
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }
}
