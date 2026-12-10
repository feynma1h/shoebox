import CoreGraphics
import Foundation
import Observation

/// Where the library keeps its app-private files. Injectable so tests can use
/// throw-away directories; nothing here ever points inside a source folder.
nonisolated struct LibraryStorage: Sendable {
    /// Index snapshots (Application Support: worth keeping, but rebuildable).
    var indexDirectory: URL
    /// Encoded thumbnails (Caches: the system may purge it under disk pressure).
    var thumbnailDirectory: URL
    var thumbnailDiskLimit: Int64 = Metrics.Pixels.thumbnailDiskLimit
    /// The source list: drive / folder names and their bookmarks. A file in a
    /// directory excluded from backups (rather than UserDefaults, which is
    /// part of every device, iCloud and Time Machine backup).
    var sourcesFile: URL

    init(indexDirectory: URL, thumbnailDirectory: URL, thumbnailDiskLimit: Int64 = Metrics.Pixels.thumbnailDiskLimit, sourcesFile: URL? = nil) {
        self.indexDirectory = indexDirectory
        self.thumbnailDirectory = thumbnailDirectory
        self.thumbnailDiskLimit = thumbnailDiskLimit
        self.sourcesFile = sourcesFile ?? indexDirectory
            .deletingLastPathComponent()
            .appending(path: "Sources", directoryHint: .isDirectory)
            .appending(path: "sources.json", directoryHint: .notDirectory)
    }

    static var standard: LibraryStorage {
        let support = URL.applicationSupportDirectory.appending(path: "Shoebox", directoryHint: .isDirectory)
        let caches = URL.cachesDirectory.appending(path: "Shoebox", directoryHint: .isDirectory)
        return LibraryStorage(
            indexDirectory: support.appending(path: "Index", directoryHint: .isDirectory),
            thumbnailDirectory: caches.appending(path: "Thumbnails", directoryHint: .isDirectory)
        )
    }

    /// Everything under one directory (tests).
    static func contained(in directory: URL) -> LibraryStorage {
        LibraryStorage(
            indexDirectory: directory.appending(path: "Index", directoryHint: .isDirectory),
            thumbnailDirectory: directory.appending(path: "Thumbnails", directoryHint: .isDirectory)
        )
    }
}

/// Reads and writes the source list file. The file is a few kilobytes in the
/// app's own container, so this is done synchronously where the list changes.
nonisolated struct SourceListStore: Sendable {
    let file: URL

    /// nil when there is no (readable) file.
    func load() -> [MediaSource]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode([MediaSource].self, from: data)
    }

    @discardableResult
    func save(_ sources: [MediaSource]) -> Bool {
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Excluding the directory covers the file from the moment it
            // exists; an atomic write replaces the file, so a flag on the file
            // itself would be lost on every save.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? directory.setResourceValues(values)
            try JSONEncoder().encode(sources).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

nonisolated enum LibraryError: LocalizedError {
    case notAReadableFolder
    /// A folder picked to grant write access is not the source's folder.
    case notTheSourceFolder(String)

    var errorDescription: String? {
        switch self {
        case .notAReadableFolder: "That location isn't a folder Shoebox can read."
        case .notTheSourceFolder(let name): "Choose the folder “\(name)” itself to allow Shoebox to change files in it."
        }
    }
}

/// The single facade the UI talks to. MainActor (module default), @Observable.
///
/// The heavy lifting lives in focused helpers — `SourceScanner` (enumeration +
/// metadata), `MediaIndex` (in-memory index + query caches), `IndexStore`
/// (snapshots), `Thumbnailer` (thumbnails + caches). This class owns the source
/// list, security-scoped access and the per-source scan lifecycle.
///
/// The members under "Lifecycle", "Sources", "Queries" and "Media loading" that
/// are the contract with the UI and must stay source
/// compatible.
@Observable
final class Library {
    private(set) var sources: [MediaSource] = []
    private(set) var statuses: [UUID: SourceStatus] = [:]
    /// Bumps every time the set of visible items changes. Views that cache
    /// derived data (sections etc.) key their work on this.
    private(set) var revision = 0
    /// Connected sources whose folder can be written to right now.
    private(set) var writableSources = Set<UUID>()
    /// What is in each connected source's Recently Deleted folder, newest
    /// deletion first. Maintained by `LibraryActions.swift`.
    var recentlyDeletedBySource: [UUID: [DeletedMedia]] = [:]
    /// Counts the changes Shoebox makes to each source's Recently Deleted list (Delete,
    /// Recover, Delete Permanently), so a reading of the folder that was overtaken by one
    /// is read again rather than written over the change. See `refreshRecentlyDeleted`.
    @ObservationIgnored var recentlyDeletedChanges: [UUID: Int] = [:]
    #if DEBUG
    /// Test hook: holds each finished reading of a Recently Deleted folder back this long
    /// before it is used, so a test can change the list in between.
    @ObservationIgnored var recentlyDeletedListingDelay: Duration = .zero
    #endif
    /// Paths removed by Delete while a scan of the source was running: batches
    /// that scan had already collected must not bring them back.
    @ObservationIgnored var locallyRemovedPaths: [UUID: Set<String>] = [:]

    /// A resolved source root whose security scope we are holding open.
    private struct ActiveRoot {
        let url: URL
        /// Whether `startAccessingSecurityScopedResource` returned true and so must be balanced.
        let isScoped: Bool
        /// Canonical path, for "same folder / nested folder" checks without touching the disk.
        let path: String
        var isWritable = false
    }

    /// What an off-main look at one source found.
    nonisolated private enum Probe: Sendable {
        /// It was connected and its folder is still there.
        case present
        /// It was connected and its folder is gone.
        case gone
        /// It was not connected; the bookmark resolved and the folder is readable.
        case opened(SourceAccess.OpenedRoot)
        /// It was not connected and still cannot be reached.
        case unavailable
    }

    /// Resumes a continuation once, whichever of several tasks gets there first.
    private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?

        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

        func open() {
            continuation?.resume()
            continuation = nil
        }
    }

    private struct Scan {
        let token: Int
        let task: Task<Void, Never>
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sourceStore: SourceListStore
    @ObservationIgnored private let store: IndexStore
    @ObservationIgnored private let thumbnailer: Thumbnailer
    @ObservationIgnored private let scanner: SourceScanner
    @ObservationIgnored private let observesStorageChanges: Bool
    @ObservationIgnored private let index = MediaIndex()
    @ObservationIgnored private var roots: [UUID: ActiveRoot] = [:]
    @ObservationIgnored private var scans: [UUID: Scan] = [:]
    @ObservationIgnored private var cleanups: [Int: Task<Void, Never>] = [:]
    /// Availability checks in flight, at most one per source.
    @ObservationIgnored private var probes: [UUID: Task<Void, Never>] = [:]
    /// Sources that were asked about again while their probe was running; the
    /// value says whether that request wants a failed scan retried.
    @ObservationIgnored private var queuedProbes: [UUID: Bool] = [:]
    /// Non-nil during `bootstrap`: probe results wait here until the source list is published.
    @ObservationIgnored private var heldOutcomes: [UUID: Probe]?
    /// Sources whose on-disk snapshot has been consulted this launch.
    @ObservationIgnored private var snapshotLoaded = Set<UUID>()
    @ObservationIgnored private var counter = 0
    @ObservationIgnored private var storageMonitor: StorageMonitor?
    @ObservationIgnored private var didBootstrap = false

    /// Where the source list lived before it moved to `LibraryStorage.sourcesFile`.
    private static let legacySourcesKey = "sources.v1"
    /// How long launch waits for drives to answer before showing the source
    /// list anyway (sources still being checked then read as disconnected).
    private static let launchGrace: Duration = .milliseconds(300)
    /// How long `addSource` waits for disconnected sources to come back before
    /// deciding whether the picked folder is new.
    private static let reconnectGrace: Duration = .seconds(2)
    /// How often refinement progress is written out while it is still running.
    private static let snapshotInterval: Duration = .seconds(30)

    /// `defaults` is only read to migrate a source list saved by earlier builds.
    init(
        defaults: UserDefaults = .standard,
        storage: LibraryStorage = .standard,
        scanner: SourceScanner = SourceScanner(),
        observesStorageChanges: Bool = true
    ) {
        self.defaults = defaults
        self.sourceStore = SourceListStore(file: storage.sourcesFile)
        self.store = IndexStore(directory: storage.indexDirectory)
        self.thumbnailer = Thumbnailer(directory: storage.thumbnailDirectory, diskLimit: storage.thumbnailDiskLimit)
        self.scanner = scanner
        self.observesStorageChanges = observesStorageChanges
    }

    // MARK: Lifecycle

    /// Call once at launch: restores saved sources, resolves bookmarks, starts scans.
    func bootstrap() async {
        guard !didBootstrap else { return }
        didBootstrap = true
        let saved = loadSavedSources()
        // Resolving a bookmark can block for as long as a sleepy drive takes to
        // spin up, so it happens off the main actor. The list is published
        // once every drive has answered or after a short grace period,
        // whichever is first: normally each source appears with its real
        // state instead of flashing "disconnected" for a frame.
        heldOutcomes = [:]
        for source in saved { startProbe(source.id, bookmark: source.bookmark, current: nil, retryingFailedScan: false) }
        await settle(saved.compactMap { probes[$0.id] }, within: Self.launchGrace)
        let held = heldOutcomes ?? [:]
        heldOutcomes = nil
        let savedIDs = Set(saved.map(\.id))
        sources = saved + sources.filter { !savedIDs.contains($0.id) }
        for source in saved {
            if let outcome = held[source.id] {
                apply(outcome, to: source.id, checked: nil, retryingFailedScan: false)
            }
        }
        if observesStorageChanges {
            storageMonitor = StorageMonitor(
                onChange: { [weak self] in self?.refreshAvailability() },
                onWillUnmount: { [weak self] volume in self?.disconnectSources(onVolume: volume) }
            )
        }
        #if DEBUG
        // Test hook: SHOEBOX_DEBUG_SOURCE=/abs/path adds that folder as a source
        // (works in the simulator and in unsandboxed test runs).
        if let path = ProcessInfo.processInfo.environment["SHOEBOX_DEBUG_SOURCE"], sources.isEmpty {
            _ = try? await addSource(at: URL(fileURLWithPath: path, isDirectory: true))
        }
        #endif
    }

    /// Suspends until no availability check, scan, metadata pass or cache
    /// clean-up is running. Mainly for tests and scripted runs; the UI should
    /// observe `statuses`.
    func waitUntilIdle() async {
        while true {
            let pending = Array(probes.values) + scans.values.map(\.task) + Array(cleanups.values)
            if pending.isEmpty { return }
            for task in pending { await task.value }
        }
    }

    // MARK: Sources

    /// `url` comes from a folder picker (security-scoped).
    ///
    /// A folder is never listed twice, and no file shows up twice in `.everything`:
    /// - Adding a folder that already is a source returns that source. This
    ///   includes a source currently shown as disconnected whose drive is in
    ///   fact back (iOS sends no mount event while the app is frontmost):
    ///   disconnected sources are re-checked first, and the one that turns out
    ///   to be this folder is reconnected and returned.
    /// - Adding a folder that lies inside an existing connected source returns
    ///   that enclosing source: everything in the folder is already there.
    /// - Adding a folder that contains existing sources is allowed. The inner
    ///   sources stay in the list (as shortcuts to those folders) and keep
    ///   answering `.source` / `.folder` queries, but `.everything` takes their
    ///   files from the outer source only. The same rule covers any overlap
    ///   that arises later (e.g. a duplicate that could not be detected because
    ///   its drive was absent): of two sources on the same folder, the one
    ///   added first is the one `.everything` uses.
    @discardableResult
    func addSource(at url: URL) async throws -> MediaSource {
        let picked = await DriveIO.run(on: DriveIO.access) { _ in SourceAccess.inspect(pickedFolder: url) }
        guard let picked else { throw LibraryError.notAReadableFolder }

        let absent = sources.filter { roots[$0.id] == nil }
        if !absent.isEmpty {
            for source in absent { probe(source.id) }
            await settle(absent.compactMap { probes[$0.id] }, within: Self.reconnectGrace)
        }
        if let existing = coveringSource(forPath: picked.path) { return existing }

        let bookmark = try picked.bookmark.get()
        let opened = await DriveIO.run(on: DriveIO.access) { _ in SourceAccess.open(bookmark) }
        // From here to the return there is no suspension point, so a second
        // `addSource` for the same folder cannot slip in between check and insert.
        if let existing = coveringSource(forPath: picked.path) {
            opened?.close()
            return existing
        }
        let source = MediaSource(id: UUID(), name: picked.name, bookmark: bookmark, dateAdded: .now, hasWriteGrant: true)
        sources.append(source)
        persistSources()
        snapshotLoaded.insert(source.id) // brand new: there is nothing on disk to load
        if let opened {
            connect(source.id, opened)
        } else {
            disconnect(source.id)
        }
        return source
    }

    func removeSource(_ id: UUID) {
        guard sources.contains(where: { $0.id == id }) else { return }
        let scan = scans.removeValue(forKey: id)?.task
        scan?.cancel()
        queuedProbes[id] = nil // a probe still in flight finds the source gone and backs out
        releaseRoot(id)
        sources.removeAll { $0.id == id }
        statuses[id] = nil
        recentlyDeletedBySource[id] = nil
        recentlyDeletedChanges[id] = nil
        locallyRemovedPaths[id] = nil
        snapshotLoaded.remove(id)
        index.removeSource(id)
        persistSources()
        updateShadowing()
        revision += 1

        counter += 1
        let key = counter
        cleanups[key] = Task { [store, thumbnailer] in
            // Wait for the cancelled scan to wind down first, otherwise a
            // snapshot write already in flight could resurrect the file.
            await scan?.value
            await store.delete(id)
            await thumbnailer.removeCachedThumbnails(forSource: id)
            self.cleanups[key] = nil
        }
    }

    /// Cancels any running scan of the source and starts a fresh (incremental) one.
    /// A disconnected source is checked for availability instead (and scanned if it is back).
    func rescan(_ id: UUID) {
        guard sources.contains(where: { $0.id == id }) else { return }
        if roots[id] != nil {
            // No reachability check here: if the folder is gone the scan says
            // so right away and the source is marked disconnected.
            startScan(id)
        } else {
            probe(id)
        }
    }

    /// Re-checks which sources are reachable (call on foreground / volume mount+unmount).
    /// Called automatically on macOS volume changes and on iOS foregrounding.
    ///
    /// Returns immediately: the checks (bookmark resolution, a `stat` per
    /// source) run off the main actor and `statuses` / `revision` change when
    /// they come back. Cheap and safe to call often — e.g. after every failed
    /// decode in the viewer: per source at most one check runs at a time, and
    /// any number of calls made meanwhile collapse into one follow-up check.
    func refreshAvailability() {
        for source in sources { probe(source.id, retryingFailedScan: true) }
    }

    /// `refreshAvailability()`, then suspends until every source has answered.
    /// Note that a drive that hangs keeps this waiting; do not block UI on it.
    func refreshAvailabilityAndWait() async {
        refreshAvailability()
        while let task = probes.values.first { await task.value }
    }

    func status(of id: UUID) -> SourceStatus { statuses[id] ?? .disconnected }

    // MARK: Queries

    /// Sorted by `date` ascending (oldest first, like Photos). Only connected sources contribute.
    /// Cached per (scope, filter): cheap to call from `body`.
    func items(in scope: LibraryScope, filter: MediaFilter = .all) -> [MediaItem] {
        // The index itself is not observable; reading `revision` is what makes
        // a view that only calls this method re-render when items change.
        _ = revision
        return index.items(in: scope, filter: filter)
    }

    func itemCount(in scope: LibraryScope, filter: MediaFilter = .all) -> Int {
        items(in: scope, filter: filter).count
    }

    /// Immediate child folders (that contain media somewhere below them), sorted by name,
    /// each with the cover `rule` picks: the item its page shows first.
    func subfolders(of sourceID: UUID, path: String, covers rule: FolderCoverRule = FolderCoverRule()) -> [FolderNode] {
        _ = revision
        return index.subfolders(of: sourceID, path: path, covers: rule)
    }

    /// File URL for an item, or nil when its source is disconnected. Security scope is already active.
    func url(for item: MediaItem) -> URL? {
        roots[item.sourceID]?.url.appending(path: item.relativePath, directoryHint: .notDirectory)
    }

    func rootURL(of sourceID: UUID) -> URL? { roots[sourceID]?.url }

    // MARK: Media loading

    /// Thumbnail whose longest side is ~`maxPixelSize` px, orientation applied. nil on failure / disconnected.
    /// Sizes up to 1024 are rounded up to 256 / 512 / 1024 and cached on disk;
    /// cancelling the calling task abandons a request that has not started yet.
    func thumbnail(for item: MediaItem, maxPixelSize: Int) async -> CGImage? {
        guard let url = url(for: item) else { return nil }
        let image = await thumbnailer.thumbnail(for: ThumbnailRequest(item: item, url: url, maxPixelSize: maxPixelSize))
        // iOS never tells us a drive was pulled while the app is frontmost; a
        // failed read is the earliest hint, so use it to notice (one `stat`,
        // off the main actor, coalesced across all the cells failing at once).
        if image == nil, !Task.isCancelled { probe(item.sourceID) }
        return image
    }

    /// Synchronous memory-cache lookup: lets a cell show an already-decoded
    /// thumbnail in its first frame instead of flashing a placeholder.
    func cachedThumbnail(for item: MediaItem, maxPixelSize: Int) -> CGImage? {
        guard let url = url(for: item) else { return nil }
        return thumbnailer.memory.image(forKey: ThumbnailRequest(item: item, url: url, maxPixelSize: maxPixelSize).cacheKey)
    }

    func details(for item: MediaItem) async -> MediaDetails {
        var details = MediaDetails()
        if let url = url(for: item) {
            details = await MetadataReader.details(at: url, kind: item.kind)
        }
        // Whatever the file would not tell us now, the index may still know.
        details.pixelWidth = details.pixelWidth ?? item.pixelWidth
        details.pixelHeight = details.pixelHeight ?? item.pixelHeight
        details.duration = details.duration ?? item.duration
        return details
    }

    // MARK: Changing files

    /// Whether Duplicate, Delete and Recover can work on the source.
    func writeAccess(for sourceID: UUID) -> WriteAccess {
        guard let source = sources.first(where: { $0.id == sourceID }), roots[sourceID] != nil else { return .unavailable }
        #if os(macOS)
        // Earlier builds made read-only bookmarks; only a new pick can widen them.
        if !source.hasWriteGrant { return .needsGrant }
        #endif
        _ = source
        return writableSources.contains(sourceID) ? .allowed : .readOnly
    }

    /// Connected sources still on a read-only grant that the user has not yet been asked about.
    var sourcesAwaitingWriteGrantPrompt: [MediaSource] {
        sources.filter { writeAccess(for: $0.id) == .needsGrant && !$0.didAskForWriteGrant }
    }

    func markAskedForWriteGrant(_ id: UUID) {
        guard let position = sources.firstIndex(where: { $0.id == id }), !sources[position].didAskForWriteGrant else { return }
        sources[position].didAskForWriteGrant = true
        persistSources()
    }

    /// `url` comes from a folder picker and must be the source's own folder:
    /// its new bookmark carries read-write access and replaces the old one.
    func grantWriteAccess(to id: UUID, pickedFolder url: URL) async throws {
        guard let source = sources.first(where: { $0.id == id }) else { return }
        let picked = await DriveIO.run(on: DriveIO.access) { _ in SourceAccess.inspect(pickedFolder: url) }
        guard let picked else { throw LibraryError.notAReadableFolder }
        guard let root = roots[id], root.path == picked.path else { throw LibraryError.notTheSourceFolder(source.name) }
        let bookmark = try picked.bookmark.get()
        let opened = await DriveIO.run(on: DriveIO.access) { _ in SourceAccess.open(bookmark) }
        guard let opened else { throw LibraryError.notAReadableFolder }
        guard let position = sources.firstIndex(where: { $0.id == id }), roots[id] != nil else {
            opened.close()
            return
        }
        sources[position].bookmark = bookmark
        sources[position].hasWriteGrant = true
        sources[position].didAskForWriteGrant = true
        persistSources()
        // Same folder, wider scope: swap the root without a rescan.
        releaseRoot(id)
        roots[id] = ActiveRoot(url: opened.url, isScoped: opened.isScoped, path: opened.path, isWritable: opened.isWritable)
        updateWritable(id)
    }

    /// The index's record for an item, refinement state included.
    func indexEntry(for item: MediaItem) -> IndexEntry? {
        index.entries(of: item.sourceID)[item.relativePath]
    }

    /// Applies a change Shoebox itself made on the drive, so the grid updates
    /// without a rescan, and writes the snapshot when no scan will.
    ///
    /// The same files can belong to more than one source (a drive and a folder on it
    /// added on its own, or one folder added twice). Each source keeps its own index,
    /// so the change is also applied, with its paths translated, to every other
    /// connected source whose folder contains or lies inside the changed source's
    /// folder. Paths outside the other source's folder are left out.
    func applyLocalChange(upserts: [IndexEntry] = [], removedPaths: [String] = [], for id: UUID) {
        var changed = applyLocalChangeToSource(upserts: upserts, removedPaths: removedPaths, for: id)
        if let rootPath = roots[id]?.path {
            for (otherID, otherRoot) in roots where otherID != id {
                guard let offset = SourcePaths.offset(from: rootPath, to: otherRoot.path) else { continue }
                let otherUpserts: [IndexEntry] = upserts.compactMap { entry in
                    guard let path = SourcePaths.translate(entry.item.relativePath, by: offset) else { return nil }
                    var moved = entry
                    moved.item = entry.item.moved(to: otherID, relativePath: path)
                    return moved
                }
                let otherRemoved = removedPaths.compactMap { SourcePaths.translate($0, by: offset) }
                guard !otherUpserts.isEmpty || !otherRemoved.isEmpty else { continue }
                if applyLocalChangeToSource(upserts: otherUpserts, removedPaths: otherRemoved, for: otherID) {
                    changed = true
                }
            }
        }
        if changed { revision += 1 }
    }

    /// One source's part of `applyLocalChange`: the index, the paths a running scan
    /// must not bring back, and the snapshot. Returns whether the index changed.
    private func applyLocalChangeToSource(upserts: [IndexEntry], removedPaths: [String], for id: UUID) -> Bool {
        if !removedPaths.isEmpty, scans[id] != nil {
            locallyRemovedPaths[id, default: []].formUnion(removedPaths)
        }
        if !upserts.isEmpty { locallyRemovedPaths[id]?.subtract(upserts.map(\.item.relativePath)) }
        guard index.apply(upserts: upserts, removedPaths: removedPaths, for: id) else { return false }
        if scans[id] == nil {
            let entries = index.entries(of: id)
            Task { [store] in await store.save(entries, for: id) }
        }
        return true
    }

    private func updateWritable(_ id: UUID) {
        let isWritable = roots[id]?.isWritable == true
        if writableSources.contains(id) != isWritable {
            if isWritable { writableSources.insert(id) } else { writableSources.remove(id) }
        }
    }

    /// Drops entries a scan collected for files Delete has since moved away.
    private func withoutLocallyRemoved(_ entries: [IndexEntry], for id: UUID) -> [IndexEntry] {
        guard let removed = locallyRemovedPaths[id], !removed.isEmpty else { return entries }
        return entries.filter { !removed.contains($0.item.relativePath) }
    }

    // MARK: Caches

    /// Bytes used by the on-disk thumbnail cache.
    func cacheSizeInBytes() async -> Int64 {
        await thumbnailer.disk.totalSize()
    }

    /// Drops all cached thumbnails (memory and disk). The index is kept.
    func clearCaches() async {
        await thumbnailer.clear()
    }

    // MARK: Source access

    private func persistSources() {
        sourceStore.save(sources)
    }

    /// The saved source list. Moves a list stored in UserDefaults by earlier
    /// builds into the backup-excluded file, once.
    private func loadSavedSources() -> [MediaSource] {
        let legacy = defaults.data(forKey: Self.legacySourcesKey)
        if let saved = sourceStore.load() {
            if legacy != nil { defaults.removeObject(forKey: Self.legacySourcesKey) }
            return saved
        }
        guard let legacy else { return [] }
        guard let saved = try? JSONDecoder().decode([MediaSource].self, from: legacy) else {
            defaults.removeObject(forKey: Self.legacySourcesKey) // unreadable: nothing to keep
            return []
        }
        // Only forget the old copy once the new one is safely on disk.
        if sourceStore.save(saved) { defaults.removeObject(forKey: Self.legacySourcesKey) }
        return saved
    }

    /// Checks one source off the main actor — is a connected one still there,
    /// is a disconnected one back — and applies what it finds. Coalesced: see
    /// `refreshAvailability`.
    private func probe(_ id: UUID, retryingFailedScan: Bool = false) {
        guard let source = sources.first(where: { $0.id == id }) else { return }
        if probes[id] != nil {
            queuedProbes[id] = (queuedProbes[id] ?? false) || retryingFailedScan
            return
        }
        startProbe(id, bookmark: source.bookmark, current: roots[id]?.url, retryingFailedScan: retryingFailedScan)
    }

    private func startProbe(_ id: UUID, bookmark: Data, current: URL?, retryingFailedScan: Bool) {
        probes[id] = Task { [weak self] in
            // Bookmark resolution, opening the security scope and `stat` can
            // each block on a sleeping or dying drive.
            let outcome: Probe = await DriveIO.run(on: DriveIO.access) { _ in
                if let current {
                    return SourceAccess.isReachableDirectory(current) ? .present : .gone
                }
                return SourceAccess.open(bookmark).map { .opened($0) } ?? .unavailable
            }
            guard let self else {
                if case .opened(let root) = outcome { root.close() }
                return
            }
            self.probes[id] = nil
            if self.heldOutcomes != nil {
                self.heldOutcomes?[id] = outcome
                return
            }
            let queued = self.queuedProbes.removeValue(forKey: id)
            self.apply(outcome, to: id, checked: current, retryingFailedScan: retryingFailedScan)
            if let queued { self.probe(id, retryingFailedScan: queued) }
        }
    }

    /// `checked` is the root the probe looked at (nil = the source had none).
    /// The world may have moved on while the probe ran, so every case
    /// re-checks that its premise still holds.
    private func apply(_ outcome: Probe, to id: UUID, checked: URL?, retryingFailedScan: Bool) {
        guard sources.contains(where: { $0.id == id }) else {
            if case .opened(let root) = outcome { root.close() } // removed meanwhile
            return
        }
        switch outcome {
        case .present:
            if retryingFailedScan, roots[id]?.url == checked, case .failed = status(of: id) { startScan(id) }
        case .gone:
            if roots[id]?.url == checked { disconnect(id) }
        case .opened(let root):
            if roots[id] == nil {
                connect(id, root)
            } else {
                root.close() // connected meanwhile by another path
            }
        case .unavailable:
            if roots[id] == nil { disconnect(id) }
        }
    }

    /// Takes over an opened root and (re)scans it.
    private func connect(_ id: UUID, _ root: SourceAccess.OpenedRoot) {
        roots[id] = ActiveRoot(url: root.url, isScoped: root.isScoped, path: root.path, isWritable: root.isWritable)
        updateWritable(id)
        if let renewed = root.renewedBookmark, let position = sources.firstIndex(where: { $0.id == id }) {
            sources[position].bookmark = renewed
            persistSources()
        }
        if index.setVisible(true, for: id) { revision += 1 }
        updateShadowing()
        startScan(id)
    }

    /// Marks a source unreachable: stops reading from it and hides its items.
    /// The in-memory index is kept so a reconnect shows them again instantly.
    private func disconnect(_ id: UUID) {
        scans.removeValue(forKey: id)?.task.cancel()
        releaseRoot(id)
        if statuses[id] != .disconnected { statuses[id] = .disconnected }
        if index.setVisible(false, for: id) { revision += 1 }
        updateShadowing()
    }

    private func releaseRoot(_ id: UUID) {
        guard let root = roots.removeValue(forKey: id) else { return }
        updateWritable(id)
        if root.isScoped { root.url.stopAccessingSecurityScopedResource() }
    }

    /// The connected source that already shows everything in the folder at
    /// `path` (canonical): the source on that very folder if there is one,
    /// otherwise the outermost source enclosing it.
    private func coveringSource(forPath path: String) -> MediaSource? {
        var enclosing: (source: MediaSource, depth: Int)?
        for source in sources {
            guard let root = roots[source.id] else { continue }
            if root.path == path { return source }
            if SourceAccess.isPath(path, inside: root.path), root.path.count < enclosing?.depth ?? .max {
                enclosing = (source, root.path.count)
            }
        }
        return enclosing?.source
    }

    /// Recomputes which connected sources `.everything` must skip because
    /// another connected source covers the same files: a source inside another
    /// one, or the later-added of two sources on the same folder.
    private func updateShadowing() {
        let connected = sources.compactMap { source in roots[source.id].map { (id: source.id, path: $0.path) } }
        var shadowed = Set<UUID>()
        for (position, candidate) in connected.enumerated() {
            let isCovered = connected.enumerated().contains { other in
                other.offset != position
                    && (SourceAccess.isPath(candidate.path, inside: other.element.path)
                        || (other.element.path == candidate.path && other.offset < position))
            }
            if isCovered { shadowed.insert(candidate.id) }
        }
        if index.setShadowed(shadowed) { revision += 1 }
    }

    /// A volume is about to be ejected: let go of every source on it right away.
    private func disconnectSources(onVolume volume: URL) {
        // Textual comparison only: this runs on the main actor while the
        // volume is going away, which is no time to ask the file system anything.
        let volumePath = SourceAccess.lexicalPath(volume)
        guard volumePath != "/" else { return }
        for (id, root) in roots {
            let paths = [root.path, SourceAccess.lexicalPath(root.url)]
            if paths.contains(where: { $0 == volumePath || SourceAccess.isPath($0, inside: volumePath) }) {
                disconnect(id)
            }
        }
    }

    /// Suspends until all `tasks` have finished or `limit` has passed, whichever is first.
    private func settle(_ tasks: [Task<Void, Never>], within limit: Duration) async {
        guard !tasks.isEmpty else { return }
        await withCheckedContinuation { continuation in
            let gate = Gate(continuation)
            let timer = Task {
                try? await Task.sleep(for: limit)
                gate.open()
            }
            Task {
                for task in tasks { await task.value }
                timer.cancel()
                gate.open()
            }
        }
    }

    // MARK: Scanning

    private func startScan(_ id: UUID) {
        guard let root = roots[id] else { return }
        let previous = scans[id]?.task
        previous?.cancel()
        counter += 1
        let token = counter
        statuses[id] = .scanning(found: 0)
        let task = Task { [weak self] in
            // Let the cancelled scan finish unwinding so two scans never
            // interleave their snapshot writes.
            await previous?.value
            // Purges Recently Deleted items past their 30 days and lists the rest.
            await self?.refreshRecentlyDeleted(id, purging: true)
            await self?.runScan(id: id, root: root.url, token: token)
        }
        scans[id] = Scan(token: token, task: task)
    }

    private func runScan(id: UUID, root: URL, token: Int) async {
        // Every suspension point below may be followed by a newer scan, a
        // disconnect or a removal; this is the "am I still wanted" test.
        func isCurrent() -> Bool { !Task.isCancelled && scans[id]?.token == token }
        defer {
            if scans[id]?.token == token {
                scans[id] = nil
                locallyRemovedPaths[id] = nil
            }
        }
        guard isCurrent() else { return }

        if !snapshotLoaded.contains(id) {
            let snapshot = await store.load(id)
            guard isCurrent() else { return }
            snapshotLoaded.insert(id)
            if let snapshot, !snapshot.isEmpty {
                index.replaceAll(snapshot, for: id)
                revision += 1
            }
        }

        let clock = ContinuousClock()
        var lastSave = clock.now
        var needsSave = false
        for await event in scanner.events(root: root, sourceID: id, known: index.entries(of: id)) {
            guard isCurrent() else { return }
            switch event {
            case .discovered(let entries, let found):
                if index.apply(upserts: withoutLocallyRemoved(entries, for: id), for: id) {
                    revision += 1
                    needsSave = true
                }
                statuses[id] = .scanning(found: found)

            case .enumerationFinished(let removedPaths, _):
                if index.apply(upserts: [], removedPaths: removedPaths, for: id) {
                    revision += 1
                    needsSave = true
                }
                // Indexed and browsable; metadata refinement continues quietly.
                statuses[id] = .connected
                if needsSave {
                    await store.save(index.entries(of: id), for: id)
                    guard isCurrent() else { return }
                    needsSave = false
                    lastSave = clock.now
                }

            case .refined(let entries):
                if index.apply(upserts: withoutLocallyRemoved(entries, for: id), for: id) { revision += 1 }
                needsSave = true // refined flags changed even if no item did
                if clock.now - lastSave >= Self.snapshotInterval {
                    await store.save(index.entries(of: id), for: id)
                    guard isCurrent() else { return }
                    needsSave = false
                    lastSave = clock.now
                }

            case .finished:
                if needsSave {
                    await store.save(index.entries(of: id), for: id)
                }

            case .unreachable:
                let isStillThere = await DriveIO.isReachableDirectory(root)
                guard isCurrent() else { return }
                if isStillThere {
                    statuses[id] = .failed("This folder couldn't be read.")
                } else {
                    disconnect(id)
                }
                return
            }
        }
    }
}
