import Foundation

/// Post-processing workspace mode shared by Photo Develop and Video Develop.
///
/// Both modes read and write the exact same `PhotoGradeSettings` and
/// `MobileGradeConfiguration` models, so switching modes never discards edits.
public enum DevelopExperienceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case colorist
    case beginner

    public static let userDefaultsKey = "veyo.develop.experienceMode"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .colorist:
            return "调色师"
        case .beginner:
            return "萌新"
        }
    }

    public var fullTitle: String {
        switch self {
        case .colorist:
            return "调色师模式"
        case .beginner:
            return "萌新模式"
        }
    }

    public var subtitle: String {
        switch self {
        case .colorist:
            return "完整专业调色：曲线、HSL、蒙版、直方图与 Log 还原"
        case .beginner:
            return "一键出片与通俗微调，自动还原 Log 灰片"
        }
    }

    public var systemImage: String {
        switch self {
        case .colorist:
            return "slider.horizontal.3"
        case .beginner:
            return "sparkles"
        }
    }

    public var toggled: DevelopExperienceMode {
        self == .colorist ? .beginner : .colorist
    }
}
