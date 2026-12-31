import Foundation
import UIKit
import VeyoMobileCore

/// Lightweight JSON index store (`<Application Support>/VeyoProjects/*.veyoproj.json`)
/// and bounded compressed thumbnail cache (`<Caches>/VeyoThumbnails/`).
/// Deleting a project removes only its index and thumbnail cache — never user media files.
@MainActor
public enum ProjectStore {
    nonisolated private static let maxThumbnailsPerProject = 200
    nonisolated private static let maxThumbnailPixelSide: CGFloat = 320
    nonisolated private static let jpegQuality: CGFloat = 0.55

    private static var projectsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("VeyoProjects", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static var thumbnailsRootDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("VeyoThumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func projectFileURL(for id: UUID) -> URL {
        projectsDirectory.appendingPathComponent("\(id.uuidString).veyoproj.json")
    }

    nonisolated private static func thumbnailDirectory(for projectID: UUID) -> URL {
        let dir = thumbnailsRootDirectory.appendingPathComponent(projectID.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated private static func thumbnailFileURL(projectID: UUID, entryID: UUID) -> URL {
        thumbnailDirectory(for: projectID).appendingPathComponent("\(entryID.uuidString).jpg")
    }

    // MARK: - Project CRUD

    public static func loadProjects() -> [VeyoProject] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(
            at: projectsDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? []

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var loaded: [VeyoProject] = []
        for url in files where url.pathExtension == "json" {
            if let data = try? Data(contentsOf: url),
               let project = try? decoder.decode(VeyoProject.self, from: data) {
                loaded.append(project)
            }
        }
        return loaded.sorted { $0.updatedAt > $1.updatedAt }
    }

    public static func createProject(name: String, workflowMode: ProjectWorkflowMode = .video) -> VeyoProject? {
        guard let validName = VeyoProject.validatedName(name) else { return nil }
        let now = Date()
        let project = VeyoProject(name: validName, workflowMode: workflowMode, createdAt: now, updatedAt: now)
        saveProject(project)
        return project
    }

    private static let persistQueue = DispatchQueue(label: "com.veyo.mobile.projectPersist", qos: .utility)

    public static func saveProject(_ project: VeyoProject) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(project) {
            try? data.write(to: projectFileURL(for: project.id), options: [.atomic])
        }
    }

    public static func saveProjectAsync(_ project: VeyoProject) {
        let url = projectFileURL(for: project.id)
        persistQueue.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            if let data = try? encoder.encode(project) {
                try? data.write(to: url, options: [.atomic])
            }
        }
    }

    public static func renameProject(id: UUID, newName: String) -> VeyoProject? {
        guard let validName = VeyoProject.validatedName(newName) else { return nil }
        var projects = loadProjects()
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return nil }
        projects[idx].name = validName
        projects[idx].updatedAt = Date()
        saveProject(projects[idx])
        return projects[idx]
    }

    public static func updateProjectWorkflowMode(id: UUID, mode: ProjectWorkflowMode) -> VeyoProject? {
        var projects = loadProjects()
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return nil }
        projects[idx].workflowMode = mode
        projects[idx].updatedAt = Date()
        saveProject(projects[idx])
        return projects[idx]
    }

    /// Deletes ONLY the lightweight JSON index and cached JPEG thumbnails; never touches user media files.
    public static func deleteProject(id: UUID) {
        let fm = FileManager.default
        try? fm.removeItem(at: projectFileURL(for: id))
        let thumbDir = thumbnailsRootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        try? fm.removeItem(at: thumbDir)
    }

    // MARK: - Bounded Compressed Thumbnail Cache

    nonisolated public static func saveThumbnail(_ image: UIImage, projectID: UUID, entryID: UUID) {
        let resized = downscale(image, maxSide: maxThumbnailPixelSide)
        guard let data = resized.jpegData(compressionQuality: jpegQuality) else { return }
        let url = thumbnailFileURL(projectID: projectID, entryID: entryID)
        try? data.write(to: url, options: [.atomic])
        trimThumbnailCacheIfNeeded(projectID: projectID)
    }

    nonisolated public static func loadThumbnail(projectID: UUID, entryID: UUID) -> UIImage? {
        let url = thumbnailFileURL(projectID: projectID, entryID: entryID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    nonisolated public static func deleteThumbnail(projectID: UUID, entryID: UUID) {
        let url = thumbnailFileURL(projectID: projectID, entryID: entryID)
        try? FileManager.default.removeItem(at: url)
    }

    public static func loadCoverThumbnail(for project: VeyoProject) -> UIImage? {
        if let coverID = project.coverEntryID,
           let img = loadThumbnail(projectID: project.id, entryID: coverID) {
            return img
        }
        for entry in project.entries {
            if let img = loadThumbnail(projectID: project.id, entryID: entry.id) {
                return img
            }
        }
        return nil
    }

    nonisolated private static func downscale(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let w = image.size.width
        let h = image.size.height
        let longest = max(w, h)
        guard longest > maxSide, longest > 0 else { return image }
        let scale = maxSide / longest
        let targetSize = CGSize(width: (w * scale).rounded(), height: (h * scale).rounded())
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    nonisolated private static func trimThumbnailCacheIfNeeded(projectID: UUID) {
        let fm = FileManager.default
        let dir = thumbnailDirectory(for: projectID)
        guard let files = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), files.count > maxThumbnailsPerProject else {
            return
        }
        let sorted = files.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        let excess = files.count - maxThumbnailsPerProject
        for url in sorted.prefix(excess) {
            try? fm.removeItem(at: url)
        }
    }
}
