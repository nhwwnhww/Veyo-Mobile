import Foundation

/// Locates camera-recorded companion proxy MP4/MOV clips alongside a `.CRM` master file.
public enum CRMProxyResolver {
    /// Generates candidate proxy file URLs matching Canon Cinema EOS / R-series naming conventions.
    public static func candidateProxyURLs(for crmURL: URL) -> [URL] {
        let directory = crmURL.deletingLastPathComponent()
        let stem = crmURL.deletingPathExtension().lastPathComponent
        let candidateFilenames = [
            "\(stem)_P.MP4",
            "\(stem)_P.mp4",
            "\(stem)_PROXY.MP4",
            "\(stem)_proxy.mp4",
            "\(stem)S03.MP4",
            "\(stem).MP4",
            "\(stem).mp4",
            "\(stem).MOV",
            "\(stem).mov",
        ]

        var candidates: [URL] = []
        let subdirs = [
            directory,
            directory.appendingPathComponent("Proxy", isDirectory: true),
            directory.appendingPathComponent("PROXY", isDirectory: true),
            directory.appendingPathComponent("SUB", isDirectory: true),
        ]
        for dir in subdirs {
            for name in candidateFilenames {
                let candidate = dir.appendingPathComponent(name)
                if candidate != crmURL && !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        return candidates
    }

    /// Scans `candidateProxyURLs(for:)` and returns the first readable proxy file, if any.
    public static func findCompanionProxy(for crmURL: URL) -> URL? {
        let fm = FileManager.default
        for candidate in candidateProxyURLs(for: crmURL) {
            if fm.isReadableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }
}
