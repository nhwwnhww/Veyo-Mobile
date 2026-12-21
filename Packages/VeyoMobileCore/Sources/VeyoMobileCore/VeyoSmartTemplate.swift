import Foundation

/// Media type accepted by a Smart Template storyboard slot.
public enum SmartTemplateMediaRequirement: String, Codable, Equatable, Hashable, Sendable {
    case video
    case photo
    case any

    public var displayBadge: String {
        switch self {
        case .video: "视频"
        case .photo: "照片"
        case .any: "视频/照片"
        }
    }
}

/// A single storyboard slot inside a `VeyoSmartTemplate` defining duration, speed, and outgoing transition.
public struct SmartTemplateSlot: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var label: String
    public var mediaRequirement: SmartTemplateMediaRequirement
    public var durationSeconds: Double
    public var speed: Double
    public var transitionToNext: WorkspaceTransitionStyle
    public var transitionDurationSeconds: Double

    public init(
        id: String,
        label: String,
        mediaRequirement: SmartTemplateMediaRequirement = .any,
        durationSeconds: Double,
        speed: Double = 1.0,
        transitionToNext: WorkspaceTransitionStyle = .none,
        transitionDurationSeconds: Double = 0.4
    ) {
        self.id = id
        self.label = label
        self.mediaRequirement = mediaRequirement
        self.durationSeconds = max(0.5, durationSeconds)
        self.speed = min(max(speed, 0.25), 4.0)
        self.transitionToNext = transitionToNext
        self.transitionDurationSeconds = min(max(transitionDurationSeconds, 0.1), 1.5)
    }
}

/// Declarative video/photo editing template that auto-assembles a ready-to-export Workspace timeline.
public struct VeyoSmartTemplate: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var subtitle: String
    public var category: String
    public var accentHex: UInt32
    public var secondaryHex: UInt32
    public var symbolName: String
    public var slots: [SmartTemplateSlot]
    public var muteOriginalAudio: Bool
    public var recommendedMusicCategory: String?
    public var musicFadeInSeconds: Double
    public var musicFadeOutSeconds: Double
    public var tags: [String]

    public init(
        id: String,
        title: String,
        subtitle: String,
        category: String,
        accentHex: UInt32 = 0x2DD4BF,
        secondaryHex: UInt32 = 0x0F172A,
        symbolName: String = "film.stack",
        slots: [SmartTemplateSlot],
        muteOriginalAudio: Bool = true,
        recommendedMusicCategory: String? = nil,
        musicFadeInSeconds: Double = 0.6,
        musicFadeOutSeconds: Double = 1.2,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.category = category
        self.accentHex = accentHex
        self.secondaryHex = secondaryHex
        self.symbolName = symbolName
        self.slots = slots
        self.muteOriginalAudio = muteOriginalAudio
        self.recommendedMusicCategory = recommendedMusicCategory
        self.musicFadeInSeconds = max(0, musicFadeInSeconds)
        self.musicFadeOutSeconds = max(0, musicFadeOutSeconds)
        self.tags = tags
    }

    public var totalDurationSeconds: Double {
        slots.reduce(0) { $0 + $1.durationSeconds }
    }

    public var slotCount: Int { slots.count }

    public var isPhotoOnly: Bool {
        !slots.isEmpty && slots.allSatisfy { $0.mediaRequirement == .photo }
    }

    public var isVideoOnly: Bool {
        !slots.isEmpty && slots.allSatisfy { $0.mediaRequirement == .video }
    }

    public var mediaSummaryLabel: String {
        if isPhotoOnly { return "照片模板" }
        if isVideoOnly { return "视频模板" }
        return "图文混剪"
    }

    /// Curated offline-ready Smart Templates shipped with Veyo Mobile.
    public static let builtInTemplates: [VeyoSmartTemplate] = [
        VeyoSmartTemplate(
            id: "builtin.travel_cinematic_4",
            title: "电影感 4 镜旅拍",
            subtitle: "大景开场、中景推进与 0.5x 慢动作收尾，适合风光与公路旅行。",
            category: "旅拍",
            accentHex: 0x14B8A6,
            secondaryHex: 0x0F292E,
            symbolName: "mountain.2.fill",
            slots: [
                SmartTemplateSlot(id: "s1", label: "开场空镜", mediaRequirement: .video, durationSeconds: 3.0, speed: 1.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.45),
                SmartTemplateSlot(id: "s2", label: "中景移动", mediaRequirement: .video, durationSeconds: 2.2, speed: 1.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.35),
                SmartTemplateSlot(id: "s3", label: "细节特写", mediaRequirement: .video, durationSeconds: 2.6, speed: 1.0, transitionToNext: .dipToBlack, transitionDurationSeconds: 0.5),
                SmartTemplateSlot(id: "s4", label: "慢镜收尾", mediaRequirement: .video, durationSeconds: 3.5, speed: 0.5, transitionToNext: .none)
            ],
            muteOriginalAudio: true,
            recommendedMusicCategory: "电影感",
            musicFadeInSeconds: 0.8,
            musicFadeOutSeconds: 1.5,
            tags: ["4 镜", "慢动作", "叠化"]
        ),
        VeyoSmartTemplate(
            id: "builtin.photo_film_reel_6",
            title: "胶片照片快闪",
            subtitle: "6 张精选摄影作品按节奏快切，快速生成高质感写真 Reel。",
            category: "照片快闪",
            accentHex: 0xF59E0B,
            secondaryHex: 0x2B1D0E,
            symbolName: "photo.stack.fill",
            slots: [
                SmartTemplateSlot(id: "p1", label: "封面定场", mediaRequirement: .photo, durationSeconds: 1.6, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.25),
                SmartTemplateSlot(id: "p2", label: "节奏切 1", mediaRequirement: .photo, durationSeconds: 1.2, transitionToNext: .none),
                SmartTemplateSlot(id: "p3", label: "节奏切 2", mediaRequirement: .photo, durationSeconds: 1.2, transitionToNext: .none),
                SmartTemplateSlot(id: "p4", label: "高光主体", mediaRequirement: .photo, durationSeconds: 1.6, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.3),
                SmartTemplateSlot(id: "p5", label: "氛围细节", mediaRequirement: .photo, durationSeconds: 1.2, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.3),
                SmartTemplateSlot(id: "p6", label: "余韵收尾", mediaRequirement: .photo, durationSeconds: 2.4, transitionToNext: .none)
            ],
            muteOriginalAudio: true,
            recommendedMusicCategory: "Flow AI",
            musicFadeInSeconds: 0.5,
            musicFadeOutSeconds: 1.2,
            tags: ["6 张照片", "快切", "写真"]
        ),
        VeyoSmartTemplate(
            id: "builtin.portrait_slowmo_3",
            title: "人像氛围慢镜头",
            subtitle: "全程 0.5x–0.75x 舒缓慢放配柔和黑场转场，突出光影与情绪。",
            category: "人像",
            accentHex: 0xEC4899,
            secondaryHex: 0x2A1121,
            symbolName: "person.crop.rectangle.stack",
            slots: [
                SmartTemplateSlot(id: "r1", label: "眼神 / 回眸", mediaRequirement: .video, durationSeconds: 3.5, speed: 0.5, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.5),
                SmartTemplateSlot(id: "r2", label: "侧颜 / 动作", mediaRequirement: .video, durationSeconds: 3.0, speed: 0.5, transitionToNext: .dipToBlack, transitionDurationSeconds: 0.55),
                SmartTemplateSlot(id: "r3", label: "远景定格", mediaRequirement: .video, durationSeconds: 3.5, speed: 0.75, transitionToNext: .none)
            ],
            muteOriginalAudio: true,
            recommendedMusicCategory: "人像",
            musicFadeInSeconds: 1.0,
            musicFadeOutSeconds: 1.8,
            tags: ["3 镜", "0.5x 慢放", "人像"]
        ),
        VeyoSmartTemplate(
            id: "builtin.daily_vlog_5",
            title: "日常 Vlog 速剪",
            subtitle: "支持视频与照片混排，保留现场环境声，适合探店与日常记录。",
            category: "Vlog",
            accentHex: 0x38BDF8,
            secondaryHex: 0x0E2233,
            symbolName: "video.badge.waveform",
            slots: [
                SmartTemplateSlot(id: "v1", label: "开场打招呼", mediaRequirement: .any, durationSeconds: 2.5, speed: 1.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.3),
                SmartTemplateSlot(id: "v2", label: "环境氛围", mediaRequirement: .any, durationSeconds: 3.0, speed: 1.0, transitionToNext: .none),
                SmartTemplateSlot(id: "v3", label: "高光瞬间", mediaRequirement: .any, durationSeconds: 2.5, speed: 1.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.3),
                SmartTemplateSlot(id: "v4", label: "特写镜头", mediaRequirement: .any, durationSeconds: 3.0, speed: 1.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.35),
                SmartTemplateSlot(id: "v5", label: "收尾画面", mediaRequirement: .any, durationSeconds: 3.5, speed: 1.0, transitionToNext: .none)
            ],
            muteOriginalAudio: false,
            recommendedMusicCategory: "Vlog",
            musicFadeInSeconds: 0.6,
            musicFadeOutSeconds: 1.4,
            tags: ["5 镜", "保留原声", "混剪"]
        ),
        VeyoSmartTemplate(
            id: "builtin.city_night_beats_5",
            title: "城市夜景卡点",
            subtitle: "前紧后松的 5 镜快节奏编排，适配 Flow AI 电子/Lo-Fi 鼓点。",
            category: "旅拍",
            accentHex: 0x8B5CF6,
            secondaryHex: 0x1B1330,
            symbolName: "sparkles",
            slots: [
                SmartTemplateSlot(id: "c1", label: "霓虹初现", mediaRequirement: .any, durationSeconds: 1.8, speed: 1.0, transitionToNext: .none),
                SmartTemplateSlot(id: "c2", label: "车流快切", mediaRequirement: .any, durationSeconds: 1.4, speed: 1.25, transitionToNext: .none),
                SmartTemplateSlot(id: "c3", label: "街角特写", mediaRequirement: .any, durationSeconds: 1.4, speed: 1.0, transitionToNext: .none),
                SmartTemplateSlot(id: "c4", label: "人影穿梭", mediaRequirement: .any, durationSeconds: 2.0, speed: 1.0, transitionToNext: .dipToBlack, transitionDurationSeconds: 0.4),
                SmartTemplateSlot(id: "c5", label: "天际线收尾", mediaRequirement: .any, durationSeconds: 2.6, speed: 0.75, transitionToNext: .none)
            ],
            muteOriginalAudio: true,
            recommendedMusicCategory: "Flow AI",
            musicFadeInSeconds: 0.3,
            musicFadeOutSeconds: 1.2,
            tags: ["5 镜", "夜景卡点", "Flow AI"]
        ),
        VeyoSmartTemplate(
            id: "builtin.minimal_triptych_3",
            title: "极简三联视觉日记",
            subtitle: "3 段舒缓叠化，给画面留足呼吸感，照片与视频均适用。",
            category: "照片快闪",
            accentHex: 0x10B981,
            secondaryHex: 0x0D241C,
            symbolName: "rectangle.split.3x1.fill",
            slots: [
                SmartTemplateSlot(id: "m1", label: "第一幕", mediaRequirement: .any, durationSeconds: 3.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.6),
                SmartTemplateSlot(id: "m2", label: "第二幕", mediaRequirement: .any, durationSeconds: 3.0, transitionToNext: .crossDissolve, transitionDurationSeconds: 0.6),
                SmartTemplateSlot(id: "m3", label: "第三幕", mediaRequirement: .any, durationSeconds: 4.0, transitionToNext: .none)
            ],
            muteOriginalAudio: true,
            recommendedMusicCategory: "旅拍",
            musicFadeInSeconds: 0.8,
            musicFadeOutSeconds: 1.5,
            tags: ["3 镜", "极简", "长叠化"]
        )
    ]
}
