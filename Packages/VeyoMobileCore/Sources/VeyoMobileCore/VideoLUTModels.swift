import Foundation

/// Built-in cinema look presets evaluated in Rec.709 space after CST input normalization.
public enum VideoBuiltInLook: String, Codable, CaseIterable, Identifiable, Sendable {
    case kodak2383 = "builtin.video.kodak2383"
    case cinemaTealOrange = "builtin.video.teal_orange"
    case cleanDaily = "builtin.video.clean_daily"
    case stageNight = "builtin.video.stage_night"
    case cinemaBW = "builtin.video.cinema_bw"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .kodak2383: "Kodak 2383"
        case .cinemaTealOrange: "电影青橙"
        case .cleanDaily: "清透日常"
        case .stageNight: "舞台夜景"
        case .cinemaBW: "电影黑白"
        }
    }

    public var badge: String {
        switch self {
        case .kodak2383: "2383"
        case .cinemaTealOrange: "青橙"
        case .cleanDaily: "清透"
        case .stageNight: "夜景"
        case .cinemaBW: "黑白"
        }
    }

    /// 1-based look index passed to `MobileGradingUniforms.builtInLookIndex`.
    public var shaderIndex: UInt32 {
        switch self {
        case .kodak2383: 1
        case .cinemaTealOrange: 2
        case .cleanDaily: 3
        case .stageNight: 4
        case .cinemaBW: 5
        }
    }

    /// Representative shadow/highlight hex colors for compact UI look card accents.
    public var swatchHexPair: (UInt32, UInt32) {
        switch self {
        case .kodak2383: (0x223843, 0xD9A05B)
        case .cinemaTealOrange: (0x0D6E7A, 0xE07A38)
        case .cleanDaily: (0x5FA8D3, 0xE8C7B2)
        case .stageNight: (0x2B2D42, 0xC99E4E)
        case .cinemaBW: (0x2A2D30, 0xDCE1E5)
        }
    }

    public static func from(presetID: String?) -> VideoBuiltInLook? {
        guard let presetID else { return nil }
        return Self(rawValue: presetID)
    }
}

/// Metadata index entry for a user-imported `.cube` 3D LUT stored under `<Application Support>/VeyoVideoLUTs/`.
public struct ImportedVideoLUT: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var filename: String
    public var gridSize: Int
    public var importedAt: Date

    public init(
        id: String = "cube.\(UUID().uuidString)",
        name: String,
        filename: String,
        gridSize: Int,
        importedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.filename = filename
        self.gridSize = gridSize
        self.importedAt = importedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case filename
        case gridSize
        case importedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.filename = try container.decode(String.self, forKey: .filename)
        self.gridSize = try container.decodeIfPresent(Int.self, forKey: .gridSize) ?? 33
        self.importedAt = try container.decodeIfPresent(Date.self, forKey: .importedAt) ?? Date()
    }
}

/// Lightweight local store for user-imported `.cube` LUT files and index metadata.
public enum VideoLUTStore {
    public static var lutDirectoryURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("VeyoVideoLUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var indexFileURL: URL {
        lutDirectoryURL.appendingPathComponent("index.json")
    }

    public static func fileURL(for lut: ImportedVideoLUT) -> URL {
        lutDirectoryURL.appendingPathComponent(lut.filename)
    }

    public static func loadImportedLUTs() -> [ImportedVideoLUT] {
        guard let data = try? Data(contentsOf: indexFileURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ImportedVideoLUT].self, from: data)) ?? []
    }

    public static func saveImportedLUTs(_ luts: [ImportedVideoLUT]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(luts) else { return }
        try? data.write(to: indexFileURL, options: .atomic)
    }

    @discardableResult
    public static func saveImportedLUTFile(data: Data, name: String, gridSize: Int) throws -> ImportedVideoLUT {
        let id = "cube.\(UUID().uuidString)"
        let filename = "\(id).cube"
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "自定义 LUT" : trimmedName
        let entry = ImportedVideoLUT(
            id: id,
            name: displayName,
            filename: filename,
            gridSize: gridSize,
            importedAt: Date()
        )
        try data.write(to: fileURL(for: entry), options: .atomic)
        var current = loadImportedLUTs()
        current.append(entry)
        saveImportedLUTs(current)
        return entry
    }

    @discardableResult
    public static func deleteImportedLUT(id: String) -> [ImportedVideoLUT] {
        var current = loadImportedLUTs()
        if let idx = current.firstIndex(where: { $0.id == id }) {
            let removed = current.remove(at: idx)
            try? FileManager.default.removeItem(at: fileURL(for: removed))
            saveImportedLUTs(current)
        }
        return current
    }

    public static func lut(withID id: String) -> ImportedVideoLUT? {
        loadImportedLUTs().first(where: { $0.id == id })
    }
}
