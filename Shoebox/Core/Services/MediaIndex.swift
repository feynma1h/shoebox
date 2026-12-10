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
        var replacedOld: [MediaItem] = []                   // what each of `replaced` was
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
                if old.date == new.date {
                    replaced.append(new)
                    replacedOld.append(old)
                } else { moved.append((old, new)) }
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
            tree.insert(added)
            var unseated = Set<FolderTree.Unseated>()
            var valid = true
            for change in moved where valid {
                valid = tree.update(from: change.old, to: change.new, unseated: &unseated)
            }
            for (old, new) in zip(replacedOld, replaced) where valid {
                // Same date, so the timeline holds; a cover may still change (modification date).
                valid = tree.update(from: old, to: new, unseated: &unseated)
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

    func subfolders(of id: UUID, path: String, covers rule: FolderCoverRule = FolderCoverRule()) -> [FolderNode] {
        guard isVisible(id) else { return [] }
        if buckets[id]?.tree == nil {
            // Built in a separate statement: `sortedItems` mutates `buckets`
            // too, and overlapping that with the assignment is an exclusivity violation.
            let tree = FolderTree(sourceID: id, items: sortedItems(of: id))
            buckets[id]?.tree = tree
        }
        // Mutating access: the tree memoises the node list of each folder asked for.
        return buckets[id]?.tree?.children(of: Self.normalized(path), covers: rule) ?? []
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

/// Which item stands for a folder on its tile: the one its page shows first.
nonisolated struct FolderCoverRule: Hashable, Sendable {
    /// The order folder pages open in.
    var sort: MediaSort = .newestFirst
    /// Whether a folder's page shows the items of its subfolders too. When it does not,
    /// the cover is the first of the folder's own items (or, in a folder holding only
    /// subfolders, the first of everything below it).
    var includesSubfolders = true
}

/// The first item of a set of items in each order, kept as items come and go.
nonisolated struct FolderCovers: Hashable, Sendable {
    private var oldest: MediaItem?
    private var newest: MediaItem?
    private var modified: MediaItem?
    private var named: MediaItem?

    subscript(sort: MediaSort) -> MediaItem? {
        get {
            switch sort {
            case .oldestFirst: oldest
            case .newestFirst: newest
            case .recentlyModified: modified
            case .name: named
            }
        }
        set {
            switch sort {
            case .oldestFirst: oldest = newValue
            case .newestFirst: newest = newValue
            case .recentlyModified: modified = newValue
            case .name: named = newValue
            }
        }
    }

    var isEmpty: Bool { newest == nil }

    /// Takes `item` wherever it comes first.
    mutating func offer(_ item: MediaItem) {
        for sort in MediaSort.allCases where self[sort].map({ sort.precedes(item, $0) }) ?? true {
            self[sort] = item
        }
    }

    mutating func merge(_ other: FolderCovers) {
        for sort in MediaSort.allCases {
            guard let candidate = other[sort] else { continue }
            if self[sort].map({ sort.precedes(candidate, $0) }) ?? true { self[sort] = candidate }
        }
    }

    /// An item changed from `old` to `new` (same id). Returns the orders whose first
    /// item it was and may no longer be (look those up again), or nil if this set had
    /// no items at all.
    mutating func update(from old: MediaItem, to new: MediaItem) -> [MediaSort]? {
        guard !isEmpty else { return nil }
        var unseated: [MediaSort] = []
        for sort in MediaSort.allCases {
            guard let first = self[sort] else { continue }
            if first.id == old.id {
                // Moved further back in this order: something else may come first now.
                if sort.precedes(old, new) { unseated.append(sort) }
                self[sort] = new
            } else if sort.precedes(new, first) {
                self[sort] = new
            }
        }
        return unseated
    }
}

/// "Children of each folder" table for one source, maintained incrementally.
nonisolated struct FolderTree: Sendable {
    private struct Tally {
        /// Media files in the folder and everything below it.
        var count = 0
        /// The first of them in each order.
        var all = FolderCovers()
        /// The first of the folder's own files (not its subfolders') in each order.
        var direct = FolderCovers()
    }

    /// A cover to look up again: of a folder (its own files, or all below it) in one order.
    struct Unseated: Hashable {
        var path: String
        var sort: MediaSort
        var direct: Bool
    }

    private let sourceID: UUID
    /// Every folder that contains media somewhere below it, by path.
    private var totals: [String: Tally] = [:]
    /// Parent path ("" = source root) → paths of its immediate child folders, in no particular order.
    private var childPaths: [String: [String]] = [:]
    /// Parent path → finished nodes per cover rule, sorted by name. Filled on demand and
    /// dropped per parent whenever one of its children changes.
    private var nodes: [String: [FolderCoverRule: [FolderNode]]] = [:]

    init(sourceID: UUID, items: [MediaItem]) {
        self.sourceID = sourceID
        insert(items)
    }

    /// Immediate child folders of `parent`, sorted by name, with the covers `rule` picks.
    mutating func children(of parent: String, covers rule: FolderCoverRule = FolderCoverRule()) -> [FolderNode] {
        if let cached = nodes[parent]?[rule] { return cached }
        guard let paths = childPaths[parent] else { return [] }
        let built = paths
            .map { path in
                let tally = totals[path] ?? Tally()
                let cover = rule.includesSubfolders ? tally.all[rule.sort] : (tally.direct[rule.sort] ?? tally.all[rule.sort])
                return FolderNode(sourceID: sourceID, path: path, itemCount: tally.count, cover: cover)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        nodes[parent, default: [:]][rule] = built
        return built
    }

    /// Adds items that were not in the tree before (any order).
    mutating func insert(_ items: [MediaItem]) {
        guard !items.isEmpty else { return }
        // Pass 1: one hash lookup per item, grouping by containing folder.
        var direct: [String: (count: Int, covers: FolderCovers)] = [:]
        for item in items {
            let folder = MediaIndex.folderPath(of: item.relativePath)
            guard !folder.isEmpty else { continue }
            direct[folder, default: (0, FolderCovers())].count += 1
            direct[folder]?.covers.offer(item)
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
                total.all.merge(tally.covers)
                if path == folder { total.direct.merge(tally.covers) }
                totals[path] = total
                nodes[parent] = nil
                path = parent
            }
        }
    }

    /// Above this many unseated covers per batch, callers rebuild the tree instead.
    static let unseatedLimit = 32

    /// An item changed (same id): its date, modification date or anything else. A cover
    /// it was, and that it may no longer be, is added to `unseated`: follow up with
    /// `findCovers`. Returns false if the tree does not know the item's folder at all
    /// (it is out of step and must be rebuilt).
    mutating func update(from old: MediaItem, to new: MediaItem, unseated: inout Set<Unseated>) -> Bool {
        let folder = MediaIndex.folderPath(of: new.relativePath)
        var path = folder
        while !path.isEmpty {
            let parent = MediaIndex.folderPath(of: path)
            guard var tally = totals[path], let lost = tally.all.update(from: old, to: new) else { return false }
            for sort in lost { unseated.insert(Unseated(path: path, sort: sort, direct: false)) }
            if path == folder {
                guard let lost = tally.direct.update(from: old, to: new) else { return false }
                for sort in lost { unseated.insert(Unseated(path: path, sort: sort, direct: true)) }
            }
            totals[path] = tally
            nodes[parent] = nil
            path = parent
        }
        return true
    }

    /// Looks up the covers in `unseated` again. `sorted` is the source's complete,
    /// date-ascending item list.
    mutating func findCovers(of unseated: Set<Unseated>, in sorted: [MediaItem]) {
        guard !unseated.isEmpty else { return }
        typealias Pending = (cover: Unseated, prefix: String)
        func contains(_ pending: Pending, _ item: MediaItem) -> Bool {
            pending.cover.direct
                ? MediaIndex.folderPath(of: item.relativePath) == pending.cover.path
                : item.relativePath.utf8.starts(with: pending.prefix.utf8)
        }
        func set(_ cover: Unseated, _ item: MediaItem?) {
            if cover.direct { totals[cover.path]?.direct[cover.sort] = item } else { totals[cover.path]?.all[cover.sort] = item }
            nodes[MediaIndex.folderPath(of: cover.path)] = nil
        }
        let bySort = Dictionary(grouping: unseated, by: \.sort)
        for (sort, covers) in bySort {
            var pending: [Pending] = covers.map { ($0, $0.path + "/") }
            switch sort {
            case .newestFirst, .oldestFirst:
                // `sorted` is in date order: walk it from the right end; the walk ends at
                // the last of the covers looked for.
                let indices: [Int] = sort == .newestFirst ? Array(sorted.indices.reversed()) : Array(sorted.indices)
                for index in indices {
                    if pending.isEmpty { break }
                    let item = sorted[index]
                    pending.removeAll { entry in
                        guard contains(entry, item) else { return false }
                        set(entry.cover, item)
                        return true
                    }
                }
                for entry in pending { set(entry.cover, nil) }
            case .recentlyModified, .name:
                // Rare (a cover's modification date changed): one pass over everything.
                var best = [MediaItem?](repeating: nil, count: pending.count)
                for item in sorted {
                    for (k, entry) in pending.enumerated() where contains(entry, item) {
                        if best[k].map({ sort.precedes(item, $0) }) ?? true { best[k] = item }
                    }
                }
                for (k, entry) in pending.enumerated() { set(entry.cover, best[k]) }
            }
        }
    }
}
