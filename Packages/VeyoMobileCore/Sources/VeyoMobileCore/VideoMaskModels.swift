import Foundation

/// 视频局部蒙版识别与创建类型
public enum VideoMaskKind: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case person
    case subject
    case sky
    case water
    case mountain
    case object
    case box
    case brush

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .person: return "人物"
        case .subject: return "主体"
        case .sky: return "天空"
        case .water: return "海面/湖面"
        case .mountain: return "山川"
        case .object: return "特写物品"
        case .box: return "框选"
        case .brush: return "魔术笔"
        }
    }

    public var systemImage: String {
        switch self {
        case .person: return "figure.stand"
        case .subject: return "viewfinder.circle"
        case .sky: return "cloud.sun.fill"
        case .water: return "water.waves"
        case .mountain: return "mountain.2.fill"
        case .object: return "cube.fill"
        case .box: return "rectangle.dashed"
        case .brush: return "scribble.variable"
        }
    }

    /// 是否为自动语义识别（无需手动先画区域即可直接触发）
    public var isAutoSemantic: Bool {
        switch self {
        case .person, .subject, .sky, .water, .mountain, .object:
            return true
        case .box, .brush:
            return false
        }
    }
}

/// 视频蒙版追踪模式（性能优先，并预留未来云端精细跟踪模型入口）
public enum VideoMaskTrackingMode: String, Codable, Hashable, Sendable, CaseIterable, Identifiable {
    case lightweightKeyframes
    case staticAnchor
    case cloudPrecisionReserved

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lightweightKeyframes: return "轻量追踪"
        case .staticAnchor: return "静态锚点"
        case .cloudPrecisionReserved: return "精细跟踪 (云端预留)"
        }
    }

    public var subtitle: String {
        switch self {
        case .lightweightKeyframes:
            return "稀疏关键帧追踪 + GPU 60fps 实时仿射插值"
        case .staticAnchor:
            return "固定当前位置，零额外追踪算力消耗"
        case .cloudPrecisionReserved:
            return "逐帧精细边缘抠像（未来通过云端模型包扩展）"
        }
    }
}

/// 归一化矩形（左上角原点，坐标范围 0...1）
public struct VideoMaskNormalizedRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
        self.width = min(max(width, 0.02), 1.0)
        self.height = min(max(height, 0.02), 1.0)
    }

    public static let fullFrame = VideoMaskNormalizedRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)
    public static let defaultCenter = VideoMaskNormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { min(1.0, x + width) }
    public var maxY: Double { min(1.0, y + height) }
    public var centerX: Double { min(max(x + width * 0.5, 0.0), 1.0) }
    public var centerY: Double { min(max(y + height * 0.5, 0.0), 1.0) }
}

/// 稀疏关键帧追踪点（用于 GPU 实时插值仿射变换）
public struct VideoMaskTransformKeyframe: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var timeSeconds: Double
    public var centerX: Double
    public var centerY: Double
    public var width: Double
    public var height: Double
    public var confidence: Double

    public init(
        id: UUID = UUID(),
        timeSeconds: Double,
        centerX: Double,
        centerY: Double,
        width: Double,
        height: Double,
        confidence: Double = 1.0
    ) {
        self.id = id
        self.timeSeconds = max(0.0, timeSeconds)
        self.centerX = min(max(centerX, 0.0), 1.0)
        self.centerY = min(max(centerY, 0.0), 1.0)
        self.width = min(max(width, 0.02), 1.0)
        self.height = min(max(height, 0.02), 1.0)
        self.confidence = min(max(confidence, 0.0), 1.0)
    }

    public var normalizedRect: VideoMaskNormalizedRect {
        VideoMaskNormalizedRect(
            x: max(0.0, centerX - width * 0.5),
            y: max(0.0, centerY - height * 0.5),
            width: width,
            height: height
        )
    }
}

/// 魔术笔圈选采样点（左上角原点归一化坐标）
public struct VideoMaskBrushPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var radius: Double

    public init(x: Double, y: Double, radius: Double = 0.055) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
        self.radius = min(max(radius, 0.01), 0.25)
    }
}

/// 视频蒙版局部调色参数
public struct VideoMaskAdjustments: Codable, Equatable, Hashable, Sendable {
    /// 曝光 (-2.0 ... +2.0 EV)
    public var exposure: Double
    /// 对比度 (-100 ... +100)
    public var contrast: Double
    /// 高光 (-100 ... +100)
    public var highlights: Double
    /// 阴影 (-100 ... +100)
    public var shadows: Double
    /// 色温 (-100 ... +100)
    public var temperature: Double
    /// 色调 (-100 ... +100)
    public var tint: Double
    /// 饱和度 (-100 ... +100)
    public var saturation: Double
    /// 边缘羽化 (0.0 ... 1.0)
    public var feather: Double
    /// 蒙版总不透明度 (0.0 ... 1.0)
    public var opacity: Double

    public init(
        exposure: Double = 0.0,
        contrast: Double = 0.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        temperature: Double = 0.0,
        tint: Double = 0.0,
        saturation: Double = 0.0,
        feather: Double = 0.16,
        opacity: Double = 1.0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.temperature = temperature
        self.tint = tint
        self.saturation = saturation
        self.feather = min(max(feather, 0.0), 1.0)
        self.opacity = min(max(opacity, 0.0), 1.0)
    }

    public static let `default` = VideoMaskAdjustments()

    public var hasColorAdjustment: Bool {
        abs(exposure) > 0.001
            || abs(contrast) > 0.01
            || abs(highlights) > 0.01
            || abs(shadows) > 0.01
            || abs(temperature) > 0.01
            || abs(tint) > 0.01
            || abs(saturation) > 0.01
    }
}

/// 单个视频蒙版图层（含锚点位置、稀疏关键帧轨迹、魔术笔笔迹与局部调色参数）
public struct VideoMaskLayer: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var kind: VideoMaskKind
    public var isEnabled: Bool
    public var isInverted: Bool
    public var anchorTimeSeconds: Double
    public var anchorBounds: VideoMaskNormalizedRect
    public var keyframes: [VideoMaskTransformKeyframe]
    public var brushPoints: [VideoMaskBrushPoint]
    public var trackingMode: VideoMaskTrackingMode
    public var adjustments: VideoMaskAdjustments
    /// 指示是否已为该蒙版生成过栅格化 Alpha 纹理（重新加载项目时可自动重建）
    public var hasRasterizedAnchorMask: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        kind: VideoMaskKind,
        isEnabled: Bool = true,
        isInverted: Bool = false,
        anchorTimeSeconds: Double = 0.0,
        anchorBounds: VideoMaskNormalizedRect = .defaultCenter,
        keyframes: [VideoMaskTransformKeyframe] = [],
        brushPoints: [VideoMaskBrushPoint] = [],
        trackingMode: VideoMaskTrackingMode = .lightweightKeyframes,
        adjustments: VideoMaskAdjustments = .default,
        hasRasterizedAnchorMask: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isEnabled = isEnabled
        self.isInverted = isInverted
        self.anchorTimeSeconds = max(0.0, anchorTimeSeconds)
        self.anchorBounds = anchorBounds
        self.keyframes = keyframes.sorted { $0.timeSeconds < $1.timeSeconds }
        self.brushPoints = brushPoints
        self.trackingMode = trackingMode
        self.adjustments = adjustments
        self.hasRasterizedAnchorMask = hasRasterizedAnchorMask
    }

    /// 计算任意播放时间戳下的实时插值包围盒（60fps O(log N) 无分配）
    public func interpolatedBounds(at timeSeconds: Double) -> VideoMaskNormalizedRect {
        guard trackingMode == .lightweightKeyframes, !keyframes.isEmpty else {
            return anchorBounds
        }
        if keyframes.count == 1 {
            return keyframes[0].normalizedRect
        }
        if timeSeconds <= keyframes[0].timeSeconds {
            return keyframes[0].normalizedRect
        }
        if let last = keyframes.last, timeSeconds >= last.timeSeconds {
            return last.normalizedRect
        }

        // 二分查找区间 [lo, hi]
        var lo = 0
        var hi = keyframes.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if keyframes[mid].timeSeconds <= timeSeconds {
                lo = mid
            } else {
                hi = mid
            }
        }

        let a = keyframes[lo]
        let b = keyframes[hi]
        let span = max(0.0001, b.timeSeconds - a.timeSeconds)
        let t = min(max((timeSeconds - a.timeSeconds) / span, 0.0), 1.0)

        let cx = a.centerX + (b.centerX - a.centerX) * t
        let cy = a.centerY + (b.centerY - a.centerY) * t
        let w = a.width + (b.width - a.width) * t
        let h = a.height + (b.height - a.height) * t

        return VideoMaskNormalizedRect(
            x: max(0.0, cx - w * 0.5),
            y: max(0.0, cy - h * 0.5),
            width: w,
            height: h
        )
    }

    /// 供 Metal GPU 单通道渲染使用的有效蒙版选择（优先当前选中且启用的蒙版，否则取最后一个启用的蒙版）
    public static func activeRenderMask(in masks: [VideoMaskLayer], preferredID: UUID?) -> VideoMaskLayer? {
        if let preferredID,
           let preferred = masks.first(where: { $0.id == preferredID && $0.isEnabled }) {
            return preferred
        }
        return masks.last(where: { $0.isEnabled })
    }
}
