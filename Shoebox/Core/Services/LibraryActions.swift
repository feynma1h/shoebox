import Foundation

/// Why an action on a file could not be done.
nonisolated enum MediaActionError: LocalizedError, Equatable {
    case notAllowed(WriteAccess, sourceID: UUID, sourceName: String)
    case unavailable

    var errorDescription: String? {
        switch self {
        case .notAllowed(.needsGrant, _, let name):
            "Shoebox can only read “\(name)”. Choose the folder again to allow changes."
        case .notAllowed(.readOnly, _, let name):
            "“\(name)” is read-only."
        case .notAllowed, .unavailable:
            "The drive isn't connected."
        }
    }
}

/// Copy, Duplicate, Delete and Recently Deleted. File work runs on
/// `DriveIO.media` (never on the main actor); the index is updated as soon as
/// each change is done, so grids update without a rescan.
extension Library {
    // MARK: Copy

    /// Puts the original file on the pasteboard, for this device only.
    func copyToPasteboard(_ item: MediaItem) async throws {
        guard let url = url(for: item) else { throw MediaActionError.unavailable }
        try await MediaPasteboard.copy(item, at: url)
    }

    // MARK: Duplicate

    /// Writes "Name copy.ext" next to the original (same dates) and indexes it.
    @discardableResult
    func duplicate(_ item: MediaItem) async throws -> MediaItem {
        let (root, _) = try writableRoot(for: item.sourceID)
        let original = root.appending(path: item.relativePath, directoryHint: .notDirectory)
        let copy = try await DriveIO.run(on: DriveIO.media) { _ in
            Result { try MediaFileOperations.duplicate(original) }
        }.get()

        let folder = item.folderPath
        let relativePath = folder.isEmpty ? copy.lastPathComponent : "\(folder)/\(copy.lastPathComponent)"
        let entry = indexEntry(for: item) ?? IndexEntry(item: item, isRefined: false)
        let duplicate = MediaItem(
            sourceID: item.sourceID,
            relativePath: relativePath,
            kind: item.kind,
            fileSize: entry.item.fileSize,
            date: entry.item.date,
            modificationDate: entry.item.modificationDate,
            pixelWidth: entry.item.pixelWidth,
            pixelHeight: entry.item.pixelHeight,
            duration: entry.item.duration
        )
        applyLocalChange(
            upserts: [IndexEntry(item: duplicate, isRefined: entry.isRefined, hasFloatingDate: entry.hasFloatingDate)],
            for: item.sourceID
        )
        return duplicate
    }

    // MARK: Delete

    /// Moves the file into the source's Recently Deleted folder and takes it out of the library.
    func moveToRecentlyDeleted(_ item: MediaItem) async throws {
        let (root, _) = try writableRoot(for: item.sourceID)
        let entry = indexEntry(for: item) ?? IndexEntry(item: item, isRefined: false)
        let sourceID = item.sourceID
        let deleted = try await DriveIO.run(on: DriveIO.media) { _ in
            Result { try MediaFileOperations.moveToRecentlyDeleted(entry, root: root, sourceID: sourceID) }
        }.get()
        applyLocalChange(removedPaths: [item.relativePath], for: sourceID)
        recentlyDeletedBySource[sourceID, default: []].insert(deleted, at: 0)
        noteRecentlyDeletedChange(sourceID)
    }

    // MARK: Recently Deleted

    /// Items in Recently Deleted on every connected source, newest deletion first.
    var recentlyDeletedItems: [DeletedMedia] {
        sources
            .filter { status(of: $0.id) != .disconnected }
            .flatMap { recentlyDeletedBySource[$0.id] ?? [] }
            .sorted { ($0.deletionDate, $0.id) > ($1.deletionDate, $1.id) }
    }

    /// Puts the file back where it was and into the library.
    @discardableResult
    func recover(_ deleted: DeletedMedia) async throws -> MediaItem {
        let (root, _) = try writableRoot(for: deleted.sourceID)
        let entry = try await DriveIO.run(on: DriveIO.media) { _ in
            Result { try MediaFileOperations.recover(deleted, root: root) }
        }.get()
        recentlyDeletedBySource[deleted.sourceID]?.removeAll { $0.id == deleted.id }
        noteRecentlyDeletedChange(deleted.sourceID)
        applyLocalChange(upserts: [entry], for: deleted.sourceID)
        return entry.item
    }

    /// Removes the file from the drive. Cannot be undone.
    func deletePermanently(_ deleted: DeletedMedia) async throws {
        let (root, _) = try writableRoot(for: deleted.sourceID)
        try await DriveIO.run(on: DriveIO.media) { _ in
            Result { try MediaFileOperations.deletePermanently(deleted, root: root) }
        }.get()
        recentlyDeletedBySource[deleted.sourceID]?.removeAll { $0.id == deleted.id }
        noteRecentlyDeletedChange(deleted.sourceID)
    }

    /// Re-reads a source's Recently Deleted folder; with `purging`, first
    /// removes for good what was deleted more than 30 days ago (only when
    /// Shoebox may write there).
    func refreshRecentlyDeleted(_ id: UUID, purging: Bool = false, now: Date = .now) async {
        guard let root = rootURL(of: id) else { return }
        let cutoff = purging && writeAccess(for: id).isAllowed
            ? now.addingTimeInterval(-TimeInterval(RecentlyDeleted.retentionDays) * 86_400)
            : nil
        // A Delete, Recover or Delete Permanently made while the folder was being read
        // is not in what was read: the list it already updated would be written over
        // with a stale one (a deleted item missing, a recovered one back). The folder on
        // the drive is the truth, so it is read again. A few readings at most: a later
        // refresh settles anything still moving after that.
        var items: [DeletedMedia] = []
        for attempt in 1...Self.recentlyDeletedReadings {
            let changes = recentlyDeletedChanges[id, default: 0]
            items = await DriveIO.run(on: DriveIO.media) { _ in
                MediaFileOperations.listRecentlyDeleted(root: root, sourceID: id, purgingBefore: cutoff)
            }
            #if DEBUG
            if recentlyDeletedListingDelay > .zero { try? await Task.sleep(for: recentlyDeletedListingDelay) }
            #endif
            guard rootURL(of: id) == root else { return } // disconnected or removed meanwhile
            if recentlyDeletedChanges[id, default: 0] == changes || attempt == Self.recentlyDeletedReadings { break }
        }
        if recentlyDeletedBySource[id] != items { recentlyDeletedBySource[id] = items }
    }

    /// How many times `refreshRecentlyDeleted` reads a folder that keeps changing under it.
    private static let recentlyDeletedReadings = 3

    /// Delete, Recover and Delete Permanently changed `id`'s Recently Deleted list.
    func noteRecentlyDeletedChange(_ id: UUID) {
        recentlyDeletedChanges[id, default: 0] += 1
    }

    private func writableRoot(for sourceID: UUID) throws -> (URL, MediaSource) {
        guard let source = sources.first(where: { $0.id == sourceID }), let root = rootURL(of: sourceID) else { throw MediaActionError.unavailable }
        let access = writeAccess(for: sourceID)
        guard access.isAllowed else { throw MediaActionError.notAllowed(access, sourceID: sourceID, sourceName: source.name) }
        return (root, source)
    }
}
