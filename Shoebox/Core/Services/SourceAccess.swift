import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Bookmark plumbing for user-granted folders.
///
/// Everything here that touches the file system is synchronous and may block
/// for as long as a drive takes to answer. `Library` (main actor) only calls
/// those functions through `DriveIO`; the ones marked "no I/O" are safe anywhere.
nonisolated enum SourceAccess {
    struct Resolved {
        let url: URL
        /// The system wants the bookmark re-created (volume renamed, OS update, …).
        let isStale: Bool
    }

    static func makeBookmark(for url: URL) throws -> Data {
        #if os(macOS)
        do {
            // Read-write scope: Duplicate, Delete and Recover change files on the
            // source, always at the user's explicit request (see docs/ARCHITECTURE.md).
            return try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            // Unsandboxed runs (tests, debug hook) cannot always mint scoped bookmarks.
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        #else
        // iOS has no explicit security-scope option: a bookmark made while the
        // picker's scope is active carries the grant implicitly.
        return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        #endif
    }

    /// nil when the bookmark cannot be resolved — typically because the volume is not mounted.
    static func resolve(_ bookmark: Data) -> Resolved? {
        var stale = false
        #if os(macOS)
        if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) {
            return Resolved(url: url, isStale: stale)
        }
        // Falls through for the plain bookmarks `makeBookmark` may have produced.
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        return Resolved(url: url, isStale: stale)
        #else
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        return Resolved(url: url, isStale: stale)
        #endif
    }

    /// A source root that is ready to be read from.
    struct OpenedRoot: Sendable {
        let url: URL
        /// Whether `startAccessingSecurityScopedResource` returned true and so must be balanced.
        let isScoped: Bool
        /// `canonicalPath(url)`, computed while we were off the main actor anyway.
        let path: String
        /// Set when the bookmark was stale and could be renewed.
        let renewedBookmark: Data?
        /// Whether the folder can be written to right now (file system and grant allowing).
        var isWritable = false

        func close() {
            if isScoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// Resolves the bookmark, opens its security scope and checks that the
    /// folder is really there. nil = not available right now (the scope is
    /// closed again in that case).
    static func open(_ bookmark: Data) -> OpenedRoot? {
        guard let resolved = resolve(bookmark) else { return nil }
        let isScoped = resolved.url.startAccessingSecurityScopedResource()
        guard isReachableDirectory(resolved.url) else {
            if isScoped { resolved.url.stopAccessingSecurityScopedResource() }
            return nil
        }
        // A stale bookmark still works once but may not next time; renew it
        // now, while the scope it granted is open.
        let renewed = resolved.isStale ? try? makeBookmark(for: resolved.url) : nil
        return OpenedRoot(
            url: resolved.url,
            isScoped: isScoped,
            path: canonicalPath(resolved.url),
            renewedBookmark: renewed,
            isWritable: isWritableDirectory(resolved.url)
        )
    }

    /// Whether files can be created in the folder: not on a read-only volume,
    /// and `access(2)` (which also answers for the sandbox grant) allows it.
    static func isWritableDirectory(_ url: URL) -> Bool {
        var probe = url
        probe.removeCachedResourceValue(forKey: .volumeIsReadOnlyKey)
        if (try? probe.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true { return false }
        return access(url.path(percentEncoded: false), W_OK) == 0
    }

    /// What `Library.addSource` needs to know about a folder the user picked.
    struct Pick: Sendable {
        let path: String
        let name: String
        /// Kept as a result: a folder that turns out to be in the library
        /// already does not need a new bookmark, so failing to make one must
        /// not be an error in that case.
        let bookmark: Result<Data, any Error>
    }

    /// `url` comes from a folder picker. Its grant only lasts while we hold
    /// its scope; the bookmark made inside it is what gives access from then on.
    /// nil = not a readable folder.
    static func inspect(pickedFolder url: URL) -> Pick? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard isReachableDirectory(url) else { return nil }
        return Pick(
            path: canonicalPath(url),
            name: displayName(for: url),
            bookmark: Result { try makeBookmark(for: url) }
        )
    }

    /// One `stat`.
    static func isReachableDirectory(_ url: URL) -> Bool {
        SourceScanner.isReachableDirectory(url)
    }

    /// Spelling-independent form of a folder path, for "is this the same folder?" checks.
    /// Resolves symlinks, so it reads the file system.
    static func canonicalPath(_ url: URL) -> String {
        withoutTrailingSlash(url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false))
    }

    /// Like `canonicalPath` but purely textual (no I/O): "." / ".." are folded, symlinks are not followed.
    static func lexicalPath(_ url: URL) -> String {
        withoutTrailingSlash(url.standardizedFileURL.path(percentEncoded: false))
    }

    private static func withoutTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// Whether the folder at `path` lies somewhere below the folder at `ancestor`
    /// (both canonical; equal paths do not count). No I/O.
    static func isPath(_ path: String, inside ancestor: String) -> Bool {
        guard path != ancestor else { return false }
        return ancestor == "/" || path.hasPrefix(ancestor + "/")
    }

    static func displayName(for url: URL) -> String {
        if let values = try? url.resourceValues(forKeys: [.volumeNameKey, .isVolumeKey]),
           values.isVolume == true, let name = values.volumeName, !name.isEmpty {
            return name
        }
        return url.lastPathComponent
    }
}

/// Tells the library when storage may have come or gone.
///
/// macOS: volume mount / unmount notifications. iOS has no public equivalent,
/// so returning to the foreground is the cue to re-check.
final class StorageMonitor {
    private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    /// - Parameters:
    ///   - onChange: something was mounted, unmounted, or the app came forward.
    ///   - onWillUnmount: a volume is about to go away (macOS); lets the library
    ///     stop reading from it so the eject is not blocked by our open files.
    init(onChange: @escaping @MainActor () -> Void, onWillUnmount: @escaping @MainActor (URL) -> Void) {
        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observe(center, name) { _ in Task { @MainActor in onChange() } }
        }
        observe(center, NSWorkspace.willUnmountNotification) { notification in
            guard let url = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in onWillUnmount(url) }
        }
        #elseif canImport(UIKit)
        observe(.default, UIApplication.willEnterForegroundNotification) { _ in Task { @MainActor in onChange() } }
        #endif
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @Sendable (Notification) -> Void) {
        tokens.append((center, center.addObserver(forName: name, object: nil, queue: .main, using: handler)))
    }

    isolated deinit {
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
