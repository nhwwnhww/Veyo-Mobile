import Foundation

/// Phase 1 mobile CST input profile selector.
public enum ColorInputProfile: String, Codable, CaseIterable, Identifiable, Sendable {
    case canonLog3ToRec709
    case canonLog2ToRec709
    case off

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .canonLog3ToRec709: "C-Log3 → Rec.709"
        case .canonLog2ToRec709: "C-Log2 → Rec.709"
        case .off: "关闭（原片）"
        }
    }

    public var detailLabel: String {
        switch self {
        case .canonLog3ToRec709: "Canon Log 3 / Cinema Gamut → Rec.709"
        case .canonLog2ToRec709: "Canon Log 2 / Cinema Gamut → Rec.709"
        case .off: "Rec.709 原片直通"
        }
    }

    public var isLog: Bool {
        switch self {
        case .canonLog3ToRec709, .canonLog2ToRec709: true
        case .off: false
        }
    }
}

/// Optional highlight compression applied after linear gamut mapping when decoding scene-referred Log inputs.
public enum MobileToneMapping: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Pure colorimetric CST without highlight compression.
    case none
    /// C2-continuous tanh shoulder above linear 0.75 preserving 0..0.75 (including 18% grey) identically.
    case softRollOff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: "关闭（精确 CST）"
        case .softRollOff: "高光柔和滚降"
        }
    }
}

/// Complete grading state for a clip in Veyo Mobile Phase 1.
public struct MobileGradeConfiguration: Codable, Equatable, Hashable, Sendable {
    public var inputProfile: ColorInputProfile
    public var toneMapping: MobileToneMapping
    public var basic: BasicGradeSettings

    public static let `default` = MobileGradeConfiguration()

    public var isDefault: Bool {
        inputProfile == .off && basic.isDefault
    }

    public init(
        inputProfile: ColorInputProfile = .off,
        toneMapping: MobileToneMapping = .softRollOff,
        basic: BasicGradeSettings = .default
    ) {
        self.inputProfile = inputProfile
        self.toneMapping = toneMapping
        self.basic = basic
    }
}
