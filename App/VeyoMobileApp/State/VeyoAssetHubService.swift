import Foundation
import VeyoMobileCore

/// Fetches the unified Google Drive `manifest.json` and downloads cloud `.cube` LUTs on demand.
public enum VeyoCloudAssetService {
    public static func fetchManifest(from source: String) async throws -> VeyoCloudAssetManifest {
        guard let primaryURL = GoogleDriveURLResolver.directDownloadURL(from: source) else {
            throw WorkspaceMusicError.invalidCatalogURL
        }

        let data = try await GoogleDrivePublicMusicCatalog.fetchDataWithFallback(
            primary: primaryURL,
            fallback: GoogleDriveURLResolver.fallbackDirectDownloadURL(from: source)
        )

        if let head = String(data: data.prefix(80), encoding: .utf8)?.lowercased(),
           head.contains("<!doctype html") || head.contains("<html") {
            throw WorkspaceMusicError.invalidCatalogPayload(
                "链接返回了网页而非 JSON，请确认 Google Drive 文件已设为「知道链接的任何人可查看」。"
            )
        }

        do {
            let decoder = JSONDecoder()
            return try decoder.decode(VeyoCloudAssetManifest.self, from: data)
        } catch {
            throw WorkspaceMusicError.invalidCatalogPayload(error.localizedDescription)
        }
    }

    public static func downloadCloudLUTData(_ entry: VeyoCloudLUTEntry) async throws -> Data {
        guard let primaryURL = entry.resolvedDownloadURL else {
            throw WorkspaceMusicError.downloadFailed("LUT 缺少有效的 Google Drive 文件 ID 或下载地址。")
        }
        let fallbackInput = entry.driveFileID ?? entry.downloadURL ?? ""
        let fallbackURL = GoogleDriveURLResolver.fallbackDirectDownloadURL(from: fallbackInput)
        let data = try await GoogleDrivePublicMusicCatalog.fetchDataWithFallback(
            primary: primaryURL,
            fallback: fallbackURL
        )
        if let head = String(data: data.prefix(80), encoding: .utf8)?.lowercased(),
           head.contains("<!doctype html") || head.contains("<html") {
            throw WorkspaceMusicError.downloadFailed("Google Drive 返回了网页而非 .cube 文件，请确认分享权限。")
        }
        return data
    }
}
