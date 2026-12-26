import Foundation

/// A single user-marked highlight segment inside a long source video during Screening.
public struct VideoHighlightSegment: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var startSeconds: Double
    public var endSeconds: Double
    public var label: String?

    public init(
        id: UUID = UUID(),
        startSeconds: Double,
        endSeconds: Double,
        label: String? = nil
    ) {
        self.id = id
        let safeStart = max(0, startSeconds.isFinite ? startSeconds : 0)
        let safeEnd = max(safeStart, endSeconds.isFinite ? endSeconds : safeStart)
        self.startSeconds = safeStart
        self.endSeconds = safeEnd
        self.label = label
    }

    public var durationSeconds: Double {
        max(0, endSeconds - startSeconds)
    }
}

/// Maps one marked highlight to its exact local `VideoTrimRange` inside a slimmed physical file.
public struct VideoHighlightLocalMapping: Equatable, Hashable, Sendable {
    public let highlight: VideoHighlightSegment
    /// Exact trim range inside the slimmed physical file (`[highlight.start - paddedStart, highlight.end - paddedStart]`).
    public let localTrimRange: VideoTrimRange

    public init(highlight: VideoHighlightSegment, localTrimRange: VideoTrimRange) {
        self.highlight = highlight
        self.localTrimRange = localTrimRange
    }
}

/// A merged physical file range on disk (`[paddedStart, paddedEnd]`) that preserves `±handleSeconds`
/// around one or more nearby highlights without duplicating overlapping footage.
public struct VideoHighlightMergedRange: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let paddedStart: Double
    public let paddedEnd: Double
    public let mappings: [VideoHighlightLocalMapping]

    public init(
        id: UUID = UUID(),
        paddedStart: Double,
        paddedEnd: Double,
        mappings: [VideoHighlightLocalMapping]
    ) {
        self.id = id
        self.paddedStart = paddedStart
        self.paddedEnd = paddedEnd
        self.mappings = mappings
    }

    public var paddedDurationSeconds: Double {
        max(0, paddedEnd - paddedStart)
    }
}

/// Pure-logic planner that expands video highlights by `±handleSeconds` (default 15s),
/// merges overlapping buffered windows, and computes local trim offsets for lossless slimming.
public enum VideoHighlightPlanner {
    public static let defaultHandleSeconds: Double = 15.0
    public static let minimumHighlightDuration: Double = 0.25

    public static func planSlimmedSegments(
        highlights: [VideoHighlightSegment],
        assetDuration: Double,
        handleSeconds: Double = defaultHandleSeconds
    ) -> [VideoHighlightMergedRange] {
        guard assetDuration.isFinite, assetDuration > minimumHighlightDuration else { return [] }
        let safeHandle = max(0, handleSeconds.isFinite ? handleSeconds : defaultHandleSeconds)

        // 1. Clamp & filter valid highlights, then sort chronologically.
        let normalized: [VideoHighlightSegment] = highlights.compactMap { seg in
            let s = min(max(0, seg.startSeconds), assetDuration)
            let e = min(max(s, seg.endSeconds), assetDuration)
            guard (e - s) >= minimumHighlightDuration else { return nil }
            return VideoHighlightSegment(id: seg.id, startSeconds: s, endSeconds: e, label: seg.label)
        }.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            return lhs.endSeconds < rhs.endSeconds
        }

        guard !normalized.isEmpty else { return [] }

        // 2. Expand each highlight by ±handleSeconds and merge overlapping/touching buffered windows.
        var grouped: [(paddedStart: Double, paddedEnd: Double, segments: [VideoHighlightSegment])] = []
        for seg in normalized {
            let pStart = max(0, seg.startSeconds - safeHandle)
            let pEnd = min(assetDuration, seg.endSeconds + safeHandle)
            if var last = grouped.last, pStart <= last.paddedEnd + 0.05 {
                last.paddedEnd = max(last.paddedEnd, pEnd)
                last.segments.append(seg)
                grouped[grouped.count - 1] = last
            } else {
                grouped.append((pStart, pEnd, [seg]))
            }
        }

        // 3. Build local trim mappings relative to each merged physical file's `paddedStart`.
        return grouped.map { group in
            let mappings = group.segments.map { seg -> VideoHighlightLocalMapping in
                let localStart = max(0, seg.startSeconds - group.paddedStart)
                let localEnd = max(localStart + minimumHighlightDuration, seg.endSeconds - group.paddedStart)
                return VideoHighlightLocalMapping(
                    highlight: seg,
                    localTrimRange: VideoTrimRange(startSeconds: localStart, endSeconds: localEnd)
                )
            }
            return VideoHighlightMergedRange(
                paddedStart: group.paddedStart,
                paddedEnd: group.paddedEnd,
                mappings: mappings
            )
        }
    }

    /// Estimates the fraction of source video duration saved (`0.0...1.0`) after keeping buffered highlights.
    public static func estimatedSpaceSavingsRatio(
        mergedRanges: [VideoHighlightMergedRange],
        assetDuration: Double
    ) -> Double {
        guard assetDuration.isFinite, assetDuration > 0 else { return 0 }
        let kept = mergedRanges.reduce(0.0) { $0 + $1.paddedDurationSeconds }
        return min(1.0, max(0.0, 1.0 - (kept / assetDuration)))
    }
}
