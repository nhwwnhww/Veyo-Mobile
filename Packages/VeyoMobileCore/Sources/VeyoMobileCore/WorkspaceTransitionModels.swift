import Foundation

// MARK: - Transition Easing & Source (macOS Parity)

public enum WorkspaceTransitionEasing: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case easeInOut
    case linear
    case easeIn
    case easeOut

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .easeInOut: "缓入缓出"
        case .linear: "线性"
        case .easeIn: "缓入"
        case .easeOut: "缓出"
        }
    }

    public func evaluate(_ t: Double) -> Double {
        let x = min(max(t.isFinite ? t : 0, 0), 1)
        switch self {
        case .linear:
            return x
        case .easeIn:
            return x * x * x
        case .easeOut:
            return 1.0 - pow(1.0 - x, 3.0)
        case .easeInOut:
            return x < 0.5
                ? 4.0 * x * x * x
                : 1.0 - pow(-2.0 * x + 2.0, 3.0) / 2.0
        }
    }
}

public enum WorkspaceTransitionSource: String, Codable, Equatable, Hashable, Sendable {
    case builtIn
    case cloud
}

// MARK: - Category Tabs (Mobile CapCut-Style Dock + Future Cloud Tab)

public enum WorkspaceTransitionCategory: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case basic
    case camera
    case mask
    case fx
    case cloud

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .basic: "基础转场"
        case .camera: "运镜转场"
        case .mask: "遮罩转场"
        case .fx: "特效转场"
        case .cloud: "云端"
        }
    }
}

// MARK: - Parameter Spec & Catalog Entry (Unified Built-in + Cloud Schema)

public struct WorkspaceTransitionParameterSpec: Codable, Equatable, Hashable, Sendable {
    public let key: String
    public let label: String
    public let defaultValue: Double
    public let minValue: Double
    public let maxValue: Double

    public init(
        key: String,
        label: String,
        defaultValue: Double,
        minValue: Double,
        maxValue: Double
    ) {
        self.key = key
        self.label = label
        self.defaultValue = defaultValue
        self.minValue = minValue
        self.maxValue = maxValue
    }
}

/// Unified descriptor for both built-in transitions and future cloud-downloaded transitions.
public struct WorkspaceTransitionCatalogEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let category: WorkspaceTransitionCategory
    public let source: WorkspaceTransitionSource
    public let version: String
    public let summary: String
    public let symbolName: String
    public let defaultDurationSec: Double
    public let parameters: [WorkspaceTransitionParameterSpec]
    /// Reserved remote package URL / cloud object ID for lightweight on-demand download.
    public let cloudPackageID: String?

    public init(
        id: String,
        name: String,
        category: WorkspaceTransitionCategory,
        source: WorkspaceTransitionSource = .builtIn,
        version: String = "1.0.0",
        summary: String,
        symbolName: String,
        defaultDurationSec: Double = 0.50,
        parameters: [WorkspaceTransitionParameterSpec] = [],
        cloudPackageID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.category = category
        self.source = source
        self.version = version
        self.summary = summary
        self.symbolName = symbolName
        self.defaultDurationSec = defaultDurationSec
        self.parameters = parameters
        self.cloudPackageID = cloudPackageID
    }

    public var defaultParameters: [String: Double] {
        var result: [String: Double] = [:]
        for spec in parameters {
            result[spec.key] = spec.defaultValue
        }
        return result
    }

    public func makeTransitionConfig() -> WorkspaceTransitionConfig {
        WorkspaceTransitionConfig(
            effectID: id,
            name: name,
            durationSeconds: defaultDurationSec,
            easing: .easeInOut,
            parameters: defaultParameters,
            source: source,
            cloudVersion: source == .cloud ? version : nil
        )
    }
}

// MARK: - Persisted Transition Configuration (macOS `TimelineTransition` Parity)

public struct WorkspaceTransitionConfig: Codable, Equatable, Hashable, Sendable {
    public static let minDurationSeconds: Double = 0.10
    public static let maxDurationSeconds: Double = 2.00
    public static let defaultDurationSeconds: Double = 0.50

    public var effectID: String
    public var name: String
    public var durationSeconds: Double
    public var easing: WorkspaceTransitionEasing
    public var parameters: [String: Double]
    public var source: WorkspaceTransitionSource
    public var cloudVersion: String?

    public init(
        effectID: String,
        name: String,
        durationSeconds: Double = WorkspaceTransitionConfig.defaultDurationSeconds,
        easing: WorkspaceTransitionEasing = .easeInOut,
        parameters: [String: Double] = [:],
        source: WorkspaceTransitionSource = .builtIn,
        cloudVersion: String? = nil
    ) {
        self.effectID = effectID
        self.name = name
        let safeDuration = durationSeconds.isFinite ? durationSeconds : Self.defaultDurationSeconds
        self.durationSeconds = min(max(Self.minDurationSeconds, safeDuration), Self.maxDurationSeconds)
        self.easing = easing
        self.parameters = parameters
        self.source = source
        self.cloudVersion = cloudVersion
    }

    private enum CodingKeys: String, CodingKey {
        case effectID
        case name
        case durationSeconds
        case easing
        case parameters
        case source
        case cloudVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.effectID = try container.decode(String.self, forKey: .effectID)
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? self.effectID
        let rawDuration = try container.decodeIfPresent(Double.self, forKey: .durationSeconds) ?? Self.defaultDurationSeconds
        let safeDuration = rawDuration.isFinite ? rawDuration : Self.defaultDurationSeconds
        self.durationSeconds = min(max(Self.minDurationSeconds, safeDuration), Self.maxDurationSeconds)
        self.easing = try container.decodeIfPresent(WorkspaceTransitionEasing.self, forKey: .easing) ?? .easeInOut
        self.parameters = try container.decodeIfPresent([String: Double].self, forKey: .parameters) ?? [:]
        self.source = try container.decodeIfPresent(WorkspaceTransitionSource.self, forKey: .source) ?? .builtIn
        self.cloudVersion = try container.decodeIfPresent(String.self, forKey: .cloudVersion)
    }

    /// Maps to legacy `WorkspaceTransitionStyle` so older builds remain backwards-compatible.
    public var legacyStyle: WorkspaceTransitionStyle {
        switch effectID {
        case "dip_to_black": return .dipToBlack
        default: return .crossDissolve
        }
    }
}

// MARK: - Cloud-Extensible Provider Protocol & Built-in Registry

/// Abstraction for transition effect catalogs.
/// Built-in presets ship in-app; future cloud providers (e.g. Google Drive / CDN manifest + LRU cache)
/// conform to this protocol so new transitions plug in without bloating the app binary.
public protocol WorkspaceTransitionCatalogProvider: Sendable {
    var providerID: String { get }
    func entries(in category: WorkspaceTransitionCategory) -> [WorkspaceTransitionCatalogEntry]
    func entry(for effectID: String) -> WorkspaceTransitionCatalogEntry?
}

public enum WorkspaceTransitionCatalog {
    public static let builtInEntries: [WorkspaceTransitionCatalogEntry] = [
        // MARK: 基础转场 (Basic)
        WorkspaceTransitionCatalogEntry(
            id: "cross_dissolve",
            name: "叠化",
            category: .basic,
            summary: "柔和淡入淡出叠化，适合人像与风景自然衔接",
            symbolName: "rectangle.on.rectangle.angled",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "intensity", label: "柔化曲线", defaultValue: 0.50, minValue: 0.0, maxValue: 1.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "blur_dissolve",
            name: "模糊",
            category: .basic,
            summary: "失焦模糊过渡后自然聚焦至下一镜头",
            symbolName: "circle.dotted",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "intensity", label: "模糊强度", defaultValue: 0.65, minValue: 0.0, maxValue: 1.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "dip_to_black",
            name: "黑场",
            category: .basic,
            summary: "平滑沉入纯黑并渐显下一片段，适合章节切换",
            symbolName: "square.fill",
            defaultDurationSec: 0.60,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "holdBlack", label: "黑场停留", defaultValue: 0.15, minValue: 0.0, maxValue: 0.4)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "dip_to_white",
            name: "白场",
            category: .basic,
            summary: "纯白闪白过渡，适合回忆与明亮日景切镜",
            symbolName: "square",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "holdWhite", label: "白场停留", defaultValue: 0.12, minValue: 0.0, maxValue: 0.4)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "light_bloom",
            name: "泛光",
            category: .basic,
            summary: "高光柔光溢出衔接，营造电影梦幻光晕",
            symbolName: "star.square",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "bloom", label: "泛光强度", defaultValue: 0.70, minValue: 0.0, maxValue: 1.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "slide_left",
            name: "左移",
            category: .basic,
            summary: "新画面从右侧平滑推入覆盖前画面",
            symbolName: "arrow.left.square",
            defaultDurationSec: 0.45
        ),
        WorkspaceTransitionCatalogEntry(
            id: "slide_right",
            name: "右移",
            category: .basic,
            summary: "新画面从左侧平滑推入覆盖前画面",
            symbolName: "arrow.right.square",
            defaultDurationSec: 0.45
        ),

        // MARK: 运镜转场 (Camera — macOS Parity IDs)
        WorkspaceTransitionCatalogEntry(
            id: "blur_left",
            name: "向左模糊",
            category: .camera,
            summary: "向左方向运动模糊与轻微位移衔接，适合快节奏横向切镜",
            symbolName: "arrow.left.to.line.compact",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "intensity", label: "模糊强度", defaultValue: 0.70, minValue: 0.0, maxValue: 1.0),
                WorkspaceTransitionParameterSpec(key: "angle", label: "微调角度 (°)", defaultValue: 0.0, minValue: -30.0, maxValue: 30.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "blur_up",
            name: "向上模糊",
            category: .camera,
            summary: "向上方向运动模糊与垂直滑切衔接，适合航拍或俯仰转场",
            symbolName: "arrow.up.to.line.compact",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "intensity", label: "模糊强度", defaultValue: 0.70, minValue: 0.0, maxValue: 1.0),
                WorkspaceTransitionParameterSpec(key: "angle", label: "微调角度 (°)", defaultValue: 0.0, minValue: -30.0, maxValue: 30.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "stretch_left",
            name: "向左拉伸",
            category: .camera,
            summary: "沿水平方向向左非线性甩镜拉伸并叠加动感模糊",
            symbolName: "chevron.left.2",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "stretch", label: "拉伸强度", defaultValue: 1.00, minValue: 0.2, maxValue: 2.0),
                WorkspaceTransitionParameterSpec(key: "motionBlur", label: "动感模糊", defaultValue: 0.65, minValue: 0.0, maxValue: 1.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "stretch_right",
            name: "向右拉伸",
            category: .camera,
            summary: "沿水平方向向右非线性甩镜拉伸并叠加动感模糊",
            symbolName: "chevron.right.2",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "stretch", label: "拉伸强度", defaultValue: 1.00, minValue: 0.2, maxValue: 2.0),
                WorkspaceTransitionParameterSpec(key: "motionBlur", label: "动感模糊", defaultValue: 0.65, minValue: 0.0, maxValue: 1.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "zoom_out",
            name: "推远",
            category: .camera,
            summary: "前画面向外推远并叠加径向模糊，后画面自然推入归位",
            symbolName: "arrow.down.right.and.arrow.up.left",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "scale", label: "缩放倍率", defaultValue: 1.65, minValue: 1.1, maxValue: 2.5),
                WorkspaceTransitionParameterSpec(key: "radialBlur", label: "径向模糊", defaultValue: 0.55, minValue: 0.0, maxValue: 1.0)
            ]
        ),
        WorkspaceTransitionCatalogEntry(
            id: "spin_cw",
            name: "旋转",
            category: .camera,
            summary: "围绕画面中心顺时针旋转并自动缩放补偿防黑边",
            symbolName: "arrow.clockwise.circle",
            defaultDurationSec: 0.50,
            parameters: [
                WorkspaceTransitionParameterSpec(key: "rotationDegrees", label: "旋转角度 (°)", defaultValue: 90.0, minValue: 45.0, maxValue: 360.0),
                WorkspaceTransitionParameterSpec(key: "zoomFill", label: "防黑边缩放", defaultValue: 1.25, minValue: 1.0, maxValue: 1.6)
            ]
        ),

        // MARK: 遮罩转场 (Mask)
        WorkspaceTransitionCatalogEntry(
            id: "wipe_left",
            name: "左擦除",
            category: .mask,
            summary: "从右向左线性遮罩擦除切换至下一片段",
            symbolName: "rectangle.lefthalf.inset.filled",
            defaultDurationSec: 0.50
        ),
        WorkspaceTransitionCatalogEntry(
            id: "wipe_right",
            name: "右擦除",
            category: .mask,
            summary: "从左向右线性遮罩擦除切换至下一片段",
            symbolName: "rectangle.righthalf.inset.filled",
            defaultDurationSec: 0.50
        ),
        WorkspaceTransitionCatalogEntry(
            id: "iris_circle",
            name: "圆形遮罩",
            category: .mask,
            summary: "以画面中心向外展开圆形遮罩切换",
            symbolName: "circle.inset.filled",
            defaultDurationSec: 0.50
        ),
        WorkspaceTransitionCatalogEntry(
            id: "barn_door",
            name: "开门遮罩",
            category: .mask,
            summary: "从画面中轴向两侧拉开切换至新镜头",
            symbolName: "rectangle.split.2x1",
            defaultDurationSec: 0.55
        ),

        // MARK: 特效转场 (FX — macOS Parity IDs)
        WorkspaceTransitionCatalogEntry(
            id: "rgb_glitch",
            name: "故障风",
            category: .fx,
            summary: "RGB 色散抖动与信号故障切镜，适合潮流与快剪",
            symbolName: "waveform.path.ecg",
            defaultDurationSec: 0.40
        ),
        WorkspaceTransitionCatalogEntry(
            id: "whip_pan",
            name: "甩镜闪切",
            category: .fx,
            summary: "高速水平甩镜叠加动态曝光闪切",
            symbolName: "arrow.left.and.right",
            defaultDurationSec: 0.40
        ),
        WorkspaceTransitionCatalogEntry(
            id: "zoom_blur",
            name: "径向拉近",
            category: .fx,
            summary: "中心高速拉近并叠加径向冲击模糊",
            symbolName: "plus.magnifyingglass",
            defaultDurationSec: 0.45
        ),
    ]

    public static func entries(
        in category: WorkspaceTransitionCategory,
        cloudEntries: [WorkspaceTransitionCatalogEntry] = []
    ) -> [WorkspaceTransitionCatalogEntry] {
        if category == .cloud {
            return cloudEntries
        }
        let local = builtInEntries.filter { $0.category == category }
        let remote = cloudEntries.filter { $0.category == category }
        return local + remote
    }

    public static func entry(
        for effectID: String,
        cloudEntries: [WorkspaceTransitionCatalogEntry] = []
    ) -> WorkspaceTransitionCatalogEntry? {
        builtInEntries.first(where: { $0.id == effectID })
            ?? cloudEntries.first(where: { $0.id == effectID })
    }

    public static func symbolName(for effectID: String) -> String {
        entry(for: effectID)?.symbolName ?? "wand.and.stars"
    }
}
