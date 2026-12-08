import Foundation

/// Translating item paths between two sources whose folders overlap (one inside the
/// other, or the same folder added twice). Pure string work on canonical folder
/// paths, as `SourceAccess.canonicalPath` produces them.
nonisolated enum SourcePaths {
    /// How a path relative to one source's folder becomes relative to another's.
    enum Offset: Equatable, Sendable {
        /// Same folder: paths are unchanged.
        case same
        /// The other folder lies inside: strip this prefix ("DCIM/Trip"), and drop paths not under it.
        case strip(String)
        /// The other folder contains this one: put this prefix in front.
        case prepend(String)
    }

    /// The offset from the source at `root` to the source at `otherRoot`, or nil when
    /// neither folder contains the other (they share no files).
    static func offset(from root: String, to otherRoot: String) -> Offset? {
        if root == otherRoot { return .same }
        if SourceAccess.isPath(otherRoot, inside: root) {
            return .strip(relative(otherRoot, under: root))
        }
        if SourceAccess.isPath(root, inside: otherRoot) {
            return .prepend(relative(root, under: otherRoot))
        }
        return nil
    }

    /// `path` (relative to the first source's folder) relative to the other source's
    /// folder; nil when the file lies outside the other folder.
    static func translate(_ path: String, by offset: Offset) -> String? {
        switch offset {
        case .same:
            return path
        case .strip(let prefix):
            guard path.hasPrefix(prefix + "/") else { return nil }
            let rest = String(path.dropFirst(prefix.count + 1))
            return rest.isEmpty ? nil : rest
        case .prepend(let prefix):
            return prefix + "/" + path
        }
    }

    /// `path` relative to `ancestor`, which contains it ("/Volumes/SD/DCIM/Trip" under
    /// "/Volumes/SD" is "DCIM/Trip").
    private static func relative(_ path: String, under ancestor: String) -> String {
        ancestor == "/" ? String(path.dropFirst()) : String(path.dropFirst(ancestor.count + 1))
    }
}

extension MediaItem {
    /// The same file as seen from another source, whose folder makes its path `relativePath`.
    nonisolated func moved(to sourceID: UUID, relativePath: String) -> MediaItem {
        MediaItem(sourceID: sourceID, relativePath: relativePath, kind: kind, fileSize: fileSize, date: date,
                  modificationDate: modificationDate, pixelWidth: pixelWidth, pixelHeight: pixelHeight,
                  duration: duration)
    }
}
