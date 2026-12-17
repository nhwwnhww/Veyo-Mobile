import Foundation
import UniformTypeIdentifiers

/// Supported camera RAW and standard still image formats for Veyo Mobile Phase 2.
public enum PhotoSupportedFormats {
    public static let rawExtensions: Set<String> = [
        "cr3", "cr2", "dng", "arw", "nef", "raf"
    ]

    public static let standardExtensions: Set<String> = [
        "heic", "heif", "jpg", "jpeg", "png", "tif", "tiff"
    ]

    public static let allExtensions: Set<String> = rawExtensions.union(standardExtensions)

    public static func isPhotoExtension(_ ext: String) -> Bool {
        allExtensions.contains(ext.lowercased())
    }

    public static func isRAWExtension(_ ext: String) -> Bool {
        rawExtensions.contains(ext.lowercased())
    }

    public static func formatBadge(forFileExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpeg": return "JPG"
        case "tiff": return "TIF"
        case "": return "PHOTO"
        default: return ext.uppercased()
        }
    }

    /// UTType identifier hint passed to `CIRAWFilter(imageData:identifierHint:)`.
    public static func typeIdentifierHint(forFileExtension ext: String) -> String? {
        let lower = ext.lowercased()
        switch lower {
        case "cr3": return "com.canon.cr3-raw-image"
        case "cr2": return "com.canon.cr2-raw-image"
        case "dng": return "com.adobe.raw-image"
        case "arw": return "com.sony.arw-raw-image"
        case "nef": return "com.nikon.raw-image"
        case "raf": return "com.fuji.raw-image"
        default:
            return UTType(filenameExtension: lower)?.identifier
        }
    }

    /// Document picker `UTType` list covering all supported RAW and still photo formats.
    public static var importUTTypes: [UTType] {
        var types: [UTType] = [.image, .rawImage, .jpeg, .png, .tiff, .heic, .heif]
        let extraExtensions = ["cr3", "cr2", "dng", "arw", "nef", "raf"]
        for ext in extraExtensions {
            if let utType = UTType(filenameExtension: ext), !types.contains(utType) {
                types.append(utType)
            }
        }
        return types
    }
}
