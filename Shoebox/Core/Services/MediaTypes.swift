import Foundation
import UniformTypeIdentifiers

/// Decides which files count as media and which directories are never worth entering.
nonisolated enum MediaClassifier {
    /// Directory names (lower-cased) that operating systems create on removable
    /// volumes. Most are dot-hidden already; the Windows ones are not.
    static let ignoredDirectoryNames: Set<String> = [
        ".trashes", ".trash", ".spotlight-v100", ".fseventsd", "$recycle.bin",
        "system volume information", ".documentrevisions-v100", ".temporaryitems",
        "lost+found", ".thumbnails",
        RecentlyDeleted.folderName.lowercased(),
    ]

    static let rawExtensions: Set<String> = [
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf",
        "rw2", "pef", "srw", "3fr", "erf", "iiq", "x3f",
    ]

    /// Fallback for extensions the system has no (non-dynamic) UTType for — e.g.
    /// camera RAW flavours on iOS, where fewer types are declared than on macOS.
    private static let fallbackPhotoExtensions: Set<String> = rawExtensions.union([
        "jpg", "jpeg", "jpe", "heic", "heif", "hif", "png", "gif", "tif", "tiff",
        "webp", "avif", "bmp",
    ])

    private static let fallbackVideoExtensions: Set<String> = [
        "mov", "qt", "mp4", "m4v", "avi", "3gp", "3g2", "mts", "m2ts",
    ]

    static func shouldSkip(name: String) -> Bool {
        // "._foo" AppleDouble companions and every other dot file are covered by the prefix test.
        name.hasPrefix(".") || ignoredDirectoryNames.contains(name.lowercased())
    }

    /// `ext` must already be lower-cased. Not cached here; the scanner keeps a
    /// per-scan cache because a drive only ever has a handful of distinct extensions.
    static func kind(forExtension ext: String) -> MediaKind? {
        guard !ext.isEmpty else { return nil }
        if let type = UTType(filenameExtension: ext), !type.isDynamic, let kind = kind(for: type) {
            return kind
        }
        // Unknown to the system, or declared without image/movie conformance
        // (happens for some RAW formats): fall back to our own table.
        if fallbackPhotoExtensions.contains(ext) { return .photo }
        if fallbackVideoExtensions.contains(ext) { return .video }
        return nil
    }

    static func kind(for type: UTType) -> MediaKind? {
        // SVG conforms to public.image but ImageIO cannot rasterise it.
        if type.conforms(to: .svg) { return nil }
        if type.conforms(to: .image) { return .photo }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return nil
    }

    static func isRAW(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if rawExtensions.contains(ext) { return true }
        return UTType(filenameExtension: ext)?.conforms(to: .rawImage) ?? false
    }
}
