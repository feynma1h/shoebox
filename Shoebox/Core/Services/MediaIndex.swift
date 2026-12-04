import Foundation

/// In-memory index of every known item, with cached query results.
///
/// Not thread-safe by design: `Library` owns one instance on the main actor.
/// Queries are called from SwiftUI `body`, so everything they return is cached
/// until the next mutation and repeated calls are a dictionary lookup.
nonisolated final class MediaIndex {
    private struct Bucket {
        /// Keyed by relative path.
        var entries: [String: IndexEntry] = [:]
        /// False while the source is disconnected: entries stay in memory (so a
        /// reconnect is instant) but do not show up in any query.
        var isVisible = false
        /// Date-ascending; nil = needs rebuilding from `entries`.
        var sorted: [MediaItem]?
        /// nil = needs rebuilding from `sorted`. Kept up to date incrementally
        /// by `apply` whenever that is possible.
        var tree: FolderTree?
    }

    private struct QueryKey: Hashable {
        let scope: LibraryScope
        let filter: MediaFilter
    }

    private var buckets: [UUID: Bucket] = [:]
    /// Sources left out of `.everything` because another source already covers
    /// their folder (see `Library.addSource`). They still answer their own
    /// `.source` / `.folder` queries.
    private var shadowed = Set<UUID>()
    private var queryCache: [QueryKey: [MediaItem]] = [:]
    /// Folder scopes are unbounded in number; this keeps a long browsing session from hoarding arrays.
    private let queryCacheLimit = 96

    init() {}

    // MARK: Mutation

    func hasSource(_ id: UUID) -> Bool { buckets[id] != nil }

    func entries(of id: UUID) -> [String: IndexEntry] { buckets[id]?.entries ?? [:] }

    func isVisible(_ id: UUID) -> Bool { buckets[id]?.isVisible ?? false }

    /// Replaces everything known about a source (used when loading a snapshot).
    func replaceAll(_ entries: [IndexEntry], for id: UUID) {
        var bucket = Bucket()
        bucket.isVisible = buckets[id]?.isVisible ?? false
        bucket.entries = Dictionary(entries.map { ($0.item.relativePath, $0) }, uniquingKeysWith: { _, last in last })
        buckets[id] = bucket
        invalidateQueries(touching: id)
    }

    /// Returns true when the visible set of items changed (callers bump their revision).
    @discardableResult
    func setVisible(_ visible: Bool, for id: UUID) -> Bool {
        var bucket = buckets[id] ?? Bucket()
        let changed = bucket.isVisible != visible
        bucket.isVisible = visible
        buckets[id] = bucket
        if changed { invalidateQueries(touching: id) }
        return changed && !bucket.entries.isEmpty
    }

    /// Declares which sources `.everything` must skip. Returns true when that
    /// changed what `.everything` contains.
    @discardableResult
    func setShadowed(_ ids: Set<UUID>) -> Bool {
        guard ids != shadowed else { return false }
        let flipped = ids.symmetricDifference(shadowed)
        shadowed = ids
        queryCache = queryCache.filter { $0.key.scope != .everything }
        return flipped.contains { id in
            buckets[id].map { $0.isVisible && !$0.entries.isEmpty } ?? false
        }
    }

    @discardableResult
    func removeSource(_ id: UUID) -> Bool {
        shadowed.remove(id)
        guard let bucket = buckets.removeValue(forKey: id) else { return false }
        invalidateQueries(touching: id)
        return bucket.isVisible && !bucket.entries.isEmpty
    }

    /// Inserts / replaces `upserts` and drops `removedPaths`. Returns true when any
    /// `MediaItem` actually changed (a flipped `isRefined` flag alone does not count).
    ///
    /// This runs on the main actor once per scan batch, for the whole duration
    /// of a scan, so its cost matters at 100k items:
    /// - an item whose date did not change (dimensions / duration filled in) is
    ///   replaced where it stands, found by binary search, and the folder tree
    ///   is patched rather than discarded;
    /// - items that are new, gone, or moved in time are located by binary
    ///   search and applied in a single merge pass over the sorted array;
    /// - the folder tree absorbs additions and date changes incrementally and
    ///   is only discarded on removals (rare: once per rescan at most) or when
    ///   a batch unseats the covers of a great many folders at once.
    ///
    /// What remains is one pass over the source's sorted array per batch
    /// (callers hold the previous array, so it cannot be edited in place);
    /// `SourceScanner` paces its batches with that in mind.
    @discardableResult
    func apply(upserts: [IndexEntry], removedPaths: [String] = [], for id: UUID) -> Bool {
        var bucket = buckets[id] ?? Bucket()
        // The bucket is written back at the end; dropping the stored copy
        // meanwhile keeps its collections uniquely referenced (no accidental copies).
        buckets[id] = nil
        defer { buckets[id] = bucket }

        // What each touched path held before this call (nil = nothing), so a
        // path mentioned twice still nets out to one change.
        var originals: [String: MediaItem?] = [:]
        for entry in upserts {
            let path = entry.item.relativePath
            let old = bucket.entries[path]
            guard old != entry else { continue }
            if originals.index(forKey: path) == nil { originals[path] = .some(old?.item) }
            bucket.entries[path] = entry
        }
        for path in removedPaths {
            guard let old = bucket.entries.removeValue(forKey: path) else { continue }
            if originals.index(forKey: path) == nil { originals[path] = .some(old.item) }
        }

        var replaced: [MediaItem] = []                      // same date, other fields changed
        var moved: [(old: MediaItem, new: MediaItem)] = []  // date changed
        var added: [MediaItem] = []
        var deleted: [MediaItem] = []
        for (path, original) in originals {
            switch (original, bucket.entries[path]?.item) {
            case (nil, let new?):
                added.append(new)
            case (let old?, nil):
                deleted.append(old)
            case (let old?, let new?) where old != new:
                if old.date == new.date { replaced.append(new) } else { moved.append((old, new)) }
            default:
                break
            }
        }
        guard !(replaced.isEmpty && moved.isEmpty && added.isEmpty && deleted.isEmpty) else { return false }

        if var sorted = bucket.sorted {
            bucket.sorted = nil
            var consistent = true
            let needsMerge = !(moved.isEmpty && added.isEmpty && deleted.isEmpty)
            var stale: [Int] = []
            var fresh: [MediaItem] = []
            for item in replaced {
                // Same date and id, hence the same position before and after.
                guard let position = Self.position(of: item, in: sorted) else { consistent = false; break }
                if needsMerge {
                    // The merge below copies the array anyway; let it carry these along.
                    stale.append(position)
                    fresh.append(item)
                } else {
                    sorted[position] = item
                }
            }
            if consistent, needsMerge {
                for item in deleted + moved.map(\.old) {
                    guard let position = Self.position(of: item, in: sorted) else { consistent = false; break }
                    stale.append(position)
                }
            }
            if consistent {
                if needsMerge {
                    stale.sort()
                    fresh.append(contentsOf: added)
                    fresh.append(contentsOf: moved.map(\.new))
                    fresh.sort(by: Self.precedes)
                    sorted = Self.merge(sorted, skipping: stale, fresh)
                }
                bucket.sorted = sorted
            }
            // Otherwise (cannot happen while `sorted` mirrors `entries`) it
            // stays nil and is rebuilt from `entries` on the next query.
        }

        if !deleted.isEmpty {
            bucket.tree = nil
        } else if var tree = bucket.tree, let sorted = bucket.sorted {
            bucket.tree = nil
            for item in replaced { tree.replace(item) }
            tree.insert(added)
            var unseated = Set<String>()
            var valid = true
            for change in moved where valid {
                valid = tree.move(from: change.old, to: change.new, unseated: &unseated)
            }
            // Each unseated cover costs a (usually short) backwards walk over
            // the timeline; beyond a handful, building the tree afresh is cheaper.
            if valid, unseated.count <= FolderTree.unseatedLimit {
                tree.findCovers(of: unseated, in: sorted)
                bucket.tree = tree
            }
        } else {
            bucket.tree = nil
        }

        invalidateQueries(touching: id)
        return true
    }

    /// Drops the cached results that could contain items of `id`.
    private func invalidateQueries(touching id: UUID) {
        guard !queryCache.isEmpty else { return }
        queryCache = queryCache.filter { cached in
            switch cached.key.scope {
            case .everything: false
            case .source(let source): source != id
            case .folder(let source, _, _): source != id
            }
        }
    }

    // MARK: Queries

    func items(in scope: LibraryScope, filter: MediaFilter = .all) -> [MediaItem] {
        let key = QueryKey(scope: scope, filter: filter)
        if let hit = queryCache[key] { return hit }
        let result: [MediaItem]
        switch filter {
        case .photos: result = items(in: scope).filter { $0.kind == .photo }
        case .videos: result = items(in: scope).filter { $0.kind == .video }
        case .all:
            switch scope {
            case .everything:
                let visible = buckets.filter { $0.value.isVisible && !shadowed.contains($0.key) }.keys
                result = visible.map { sortedItems(of: $0) }
                    .sorted { $0.count > $1.count }
                    .reduce(into: []) { $0 = Self.merge($0, $1) }
            case .source(let id):
                result = isVisible(id) ? sortedItems(of: id) : []
            case .folder(let id, let path, let recursive):
                let all = isVisible(id) ? sortedItems(of: id) : []
                let path = Self.normalized(path)
                if path.isEmpty {
                    result = recursive ? all : all.filter { !$0.relativePath.utf8.contains(Self.slash) }
                } else if recursive {
                    let prefix = path + "/"
                    result = all.filter { $0.relativePath.utf8.starts(with: prefix.utf8) }
                } else {
                    result = all.filter { Self.folderPath(of: $0.relativePath) == path }
                }
            }
        }
        if queryCache.count >= queryCacheLimit { queryCache.removeAll(keepingCapacity: true) }
        queryCache[key] = result
        return result
    }

    func subfolders(of id: UUID, path: String) -> [FolderNode] {
        guard isVisible(id) else { return [] }
        if buckets[id]?.tree == nil {
            // Built in a separate statement: `sortedItems` mutates `buckets`
            // too, and overlapping that with the assignment is an exclusivity violation.
            let tree = FolderTree(sourceID: id, items: sortedItems(of: id))
            buckets[id]?.tree = tree
        }
        // Mutating access: the tree memoises the node list of each folder asked for.
        return buckets[id]?.tree?.children(of: Self.normalized(path)) ?? []
    }

    private func sortedItems(of id: UUID) -> [MediaItem] {
        guard let bucket = buckets[id] else { return [] }
        if let sorted = bucket.sorted { return sorted }
        let sorted = bucket.entries.values.map(\.item).sorted(by: Self.precedes)
        buckets[id]?.sorted = sorted
        return sorted
    }

    // MARK: Helpers

    private static let slash = UInt8(ascii: "/")

    /// Date ascending; the id tie-break keeps the order stable across rebuilds
    /// (bursts and copied files routinely share a timestamp).
    static func precedes(_ a: MediaItem, _ b: MediaItem) -> Bool {
        a.date != b.date ? a.date < b.date : a.id < b.id
    }

    /// Merges two date-ascending arrays, leaving out the elements of `a` at
    /// the (ascending) positions in `skipping`. One pass.
    static func merge(_ a: [MediaItem], skipping: [Int] = [], _ b: [MediaItem]) -> [MediaItem] {
        if skipping.isEmpty {
            if a.isEmpty { return b }
            if b.isEmpty { return a }
            // Common while enumerating in file-date order: everything new belongs at the end.
            if let last = a.last, let first = b.first, precedes(last, first) {
                var out = a
                out.append(contentsOf: b)
                return out
            }
        }
        var out: [MediaItem] = []
        out.reserveCapacity(max(0, a.count - skipping.count) + b.count)
        var i = 0, j = 0, s = 0
        while i < a.count {
            if s < skipping.count, skipping[s] == i {
                s += 1
                i += 1
                continue
            }
            while j < b.count, precedes(b[j], a[i]) {
                out.append(b[j])
                j += 1
            }
            out.append(a[i])
            i += 1
        }
        out.append(contentsOf: b[j...])
        return out
    }

    /// First position whose element does not precede `item`.
    private static func lowerBound(of item: MediaItem, in sorted: [MediaItem]) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if precedes(sorted[middle], item) { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// Where the item with `item`'s id and date sits in `sorted`.
    private static func position(of item: MediaItem, in sorted: [MediaItem]) -> Int? {
        let index = lowerBound(of: item, in: sorted)
        return index < sorted.count && sorted[index].id == item.id ? index : nil
    }

    /// Same result as `MediaItem.folderPath` without the NSString round trip
    /// (this runs once per item when building the tree).
    static func folderPath(of relativePath: String) -> String {
        guard let index = relativePath.utf8.lastIndex(of: slash) else { return "" }
        return String(relativePath[..<index])
    }

    private static func normalized(_ path: String) -> String {
        guard path.hasPrefix("/") || path.hasSuffix("/") else { return path }
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

/// "Children of each folder" table for one source, maintained incrementally.
nonisolated struct FolderTree: Sendable {
    private struct Tally {
        /// Media files in the folder and everything below it.
        var count = 0
        /// The most recent of them.
        var cover: MediaItem?
    }

    private let sourceID: UUID
    /// Every folder that contains media somewhere below it, by path.
    private var totals: [String: Tally] = [:]
    /// Parent path ("" = source root) → paths of its immediate child folders, in no particular order.
    private var childPaths: [String: [String]] = [:]
    /// Parent path → finished nodes, sorted by name. Filled on demand and
    /// dropped per parent whenever one of its children changes.
    private var nodes: [String: [FolderNode]] = [:]

    init(sourceID: UUID, items: [MediaItem]) {
        self.sourceID = sourceID
        insert(items)
    }

    /// Immediate child folders of `parent`, sorted by name.
    mutating func children(of parent: String) -> [FolderNode] {
        if let cached = nodes[parent] { return cached }
        guard let paths = childPaths[parent] else { return [] }
        let built = paths
            .map { path in
                let tally = totals[path] ?? Tally()
                return FolderNode(sourceID: sourceID, path: path, itemCount: tally.count, cover: tally.cover)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        nodes[parent] = built
        return built
    }

    /// Adds items that were not in the tree before (any order).
    mutating func insert(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        // Pass 1: one hash lookup per item, grouping by containing folder.
        var direct: [String: Tally] = [:]
        for item in items {
            let folder = MediaIndex.folderPath(of: item.relativePath)
            guard !folder.isEmpty else { continue }
            var tally = direct[folder] ?? Tally()
            tally.count += 1
            if tally.cover.map({ MediaIndex.precedes($0, item) }) ?? true { tally.cover = item }
            direct[folder] = tally
        }
        // Pass 2: roll each folder's tally up into its ancestors. There are far
        // fewer folders than items, so this is where the per-level work belongs.
        for (folder, tally) in direct {
            var path = folder
            while !path.isEmpty {
                let parent = MediaIndex.folderPath(of: path)
                var total: Tally
                if let existing = totals[path] {
                    total = existing
                } else {
                    total = Tally()
                    childPaths[parent, default: []].append(path)
                }
                total.count += tally.count
                if let candidate = tally.cover, total.cover.map({ MediaIndex.precedes($0, candidate) }) ?? true {
                    total.cover = candidate
                }
                totals[path] = total
                nodes[parent] = nil
                path = parent
            }
        }
    }

    /// `item` changed without moving in time (same id, same date): only a
    /// cover showing the old value needs refreshing.
    mutating func replace(_ item: MediaItem) {
        var path = MediaIndex.folderPath(of: item.relativePath)
        while !path.isEmpty {
            let parent = MediaIndex.folderPath(of: path)
            if totals[path]?.cover?.id == item.id {
                totals[path]?.cover = item
                nodes[parent] = nil
            }
            path = parent
        }
    }

    /// Above this many unseated covers per batch, callers rebuild the tree instead.
    static let unseatedLimit = 32

    /// An item's date changed. A folder whose cover it was, and which it may
    /// no longer be the most recent item of, is added to `unseated`: follow up
    /// with `findCovers`. Returns false if the tree does not know the item's
    /// folder at all (it is out of step and must be rebuilt).
    mutating func move(from old: MediaItem, to new: MediaItem, unseated: inout Set<String>) -> Bool {
        var path = MediaIndex.folderPath(of: new.relativePath)
        while !path.isEmpty {
            let parent = MediaIndex.folderPath(of: path)
            guard let cover = totals[path]?.cover else { return false }
            if cover.id == old.id {
                // Moved later: still the most recent. Moved earlier: maybe not.
                if MediaIndex.precedes(new, old) { unseated.insert(path) }
                totals[path]?.cover = new
                nodes[parent] = nil
            } else if MediaIndex.precedes(cover, new) {
                totals[path]?.cover = new
                nodes[parent] = nil
            }
            path = parent
        }
        return true
    }

    /// Looks up the most recent item of each folder in `folders` again.
    /// `sorted` is the source's complete, date-ascending item list.
    mutating func findCovers(of folders: Set<String>, in sorted: [MediaItem]) {
        var pending = folders.map { (path: $0, prefix: $0 + "/") }
        var index = sorted.count
        // Newest first: the walk ends at the oldest of the covers looked for.
        while !pending.isEmpty, index > 0 {
            index -= 1
            let item = sorted[index]
            pending.removeAll { folder in
                guard item.relativePath.utf8.starts(with: folder.prefix.utf8) else { return false }
                totals[folder.path]?.cover = item
                nodes[MediaIndex.folderPath(of: folder.path)] = nil
                return true
            }
        }
    }
}
