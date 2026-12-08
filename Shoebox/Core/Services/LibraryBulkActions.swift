import Foundation

/// What a Duplicate or Delete of several items did.
nonisolated struct BulkActionOutcome: Sendable {
    /// Delete: the items moved to Recently Deleted. Duplicate: the new copies, in order.
    var succeeded: [MediaItem] = []
    var failures: [Failure] = []

    struct Failure: Sendable {
        let item: MediaItem
        let error: any Error
    }

    var attempted: Int { succeeded.count + failures.count }
}

/// Copy, Duplicate and Delete for a selection of many items. The file work for
/// each drive runs in one go on `DriveIO.media`; the index changes are applied
/// together at the end, so the grid updates once however many items there are.
extension Library {
    /// Puts every original on the pasteboard, for this device only.
    func copyToPasteboard(_ items: [MediaItem]) async throws {
        if items.count == 1 {
            try await copyToPasteboard(items[0])
            return
        }
        let files = items.compactMap { item in url(for: item).map { MediaPasteboard.File(item: item, url: $0) } }
        guard !files.isEmpty else { throw MediaActionError.unavailable }
        MediaPasteboard.copy(files)
    }

    /// Writes "Name copy.ext" next to each original, in order.
    func duplicate(_ items: [MediaItem]) async -> BulkActionOutcome {
        var outcome = BulkActionOutcome()
        var upserts: [(UUID, [IndexEntry])] = []
        for (sourceID, group) in Self.groupedBySource(items) {
            let root: URL
            do {
                root = try writableRoot(forBulk: sourceID)
            } catch {
                outcome.failures += group.map { BulkActionOutcome.Failure(item: $0, error: error) }
                continue
            }
            let originals = group.map { root.appending(path: $0.relativePath, directoryHint: .notDirectory) }
            let results = await DriveIO.run(on: DriveIO.media) { _ in
                originals.map { original in Result { try MediaFileOperations.duplicate(original) } }
            }
            var entries: [IndexEntry] = []
            for (item, result) in zip(group, results) {
                switch result {
                case .success(let copy):
                    let entry = duplicateEntry(of: item, named: copy.lastPathComponent)
                    entries.append(entry)
                    outcome.succeeded.append(entry.item)
                case .failure(let error):
                    outcome.failures.append(BulkActionOutcome.Failure(item: item, error: error))
                }
            }
            upserts.append((sourceID, entries))
        }
        for (sourceID, entries) in upserts where !entries.isEmpty {
            applyLocalChange(upserts: entries, for: sourceID)
        }
        return outcome
    }

    /// Moves every file into its source's Recently Deleted folder and takes them
    /// out of the library.
    func moveToRecentlyDeleted(_ items: [MediaItem]) async -> BulkActionOutcome {
        var outcome = BulkActionOutcome()
        var removals: [(UUID, [String], [DeletedMedia])] = []
        for (sourceID, group) in Self.groupedBySource(items) {
            let root: URL
            do {
                root = try writableRoot(forBulk: sourceID)
            } catch {
                outcome.failures += group.map { BulkActionOutcome.Failure(item: $0, error: error) }
                continue
            }
            let entries = group.map { indexEntry(for: $0) ?? IndexEntry(item: $0, isRefined: false) }
            let results = await DriveIO.run(on: DriveIO.media) { _ in
                entries.map { entry in
                    Result { try MediaFileOperations.moveToRecentlyDeleted(entry, root: root, sourceID: sourceID) }
                }
            }
            var paths: [String] = []
            var deleted: [DeletedMedia] = []
            for (item, result) in zip(group, results) {
                switch result {
                case .success(let moved):
                    paths.append(item.relativePath)
                    deleted.append(moved)
                    outcome.succeeded.append(item)
                case .failure(let error):
                    outcome.failures.append(BulkActionOutcome.Failure(item: item, error: error))
                }
            }
            removals.append((sourceID, paths, deleted))
        }
        for (sourceID, paths, deleted) in removals where !paths.isEmpty {
            applyLocalChange(removedPaths: paths, for: sourceID)
            recentlyDeletedBySource[sourceID, default: []].insert(contentsOf: deleted.reversed(), at: 0)
            noteRecentlyDeletedChange(sourceID)
        }
        return outcome
    }

    /// Items grouped by drive, drives in the order their first item appears,
    /// items in their own order.
    private static func groupedBySource(_ items: [MediaItem]) -> [(UUID, [MediaItem])] {
        var order: [UUID] = []
        var groups: [UUID: [MediaItem]] = [:]
        for item in items {
            if groups[item.sourceID] == nil { order.append(item.sourceID) }
            groups[item.sourceID, default: []].append(item)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    private func writableRoot(forBulk sourceID: UUID) throws -> URL {
        guard let source = sources.first(where: { $0.id == sourceID }), let root = rootURL(of: sourceID) else {
            throw MediaActionError.unavailable
        }
        let access = writeAccess(for: sourceID)
        guard access.isAllowed else { throw MediaActionError.notAllowed(access, sourceID: sourceID, sourceName: source.name) }
        return root
    }

    /// The index entry of a copy of `item` called `filename`, in the same folder,
    /// with the original's dates and metadata (as the single Duplicate makes it).
    private func duplicateEntry(of item: MediaItem, named filename: String) -> IndexEntry {
        let folder = item.folderPath
        let entry = indexEntry(for: item) ?? IndexEntry(item: item, isRefined: false)
        let copy = MediaItem(
            sourceID: item.sourceID,
            relativePath: folder.isEmpty ? filename : "\(folder)/\(filename)",
            kind: item.kind,
            fileSize: entry.item.fileSize,
            date: entry.item.date,
            modificationDate: entry.item.modificationDate,
            pixelWidth: entry.item.pixelWidth,
            pixelHeight: entry.item.pixelHeight,
            duration: entry.item.duration
        )
        return IndexEntry(item: copy, isRefined: entry.isRefined, hasFloatingDate: entry.hasFloatingDate)
    }
}
