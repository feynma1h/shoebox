import Foundation

/// Walks a source folder off the main actor (and off the cooperative pool: the
/// blocking file-system work runs on `DriveIO.scan`) and reports what it finds
/// as a stream of events, in two phases:
///
/// 1. Enumeration — every media file with its file-system dates, delivered in
///    throttled batches so a 100k-file drive fills the grid progressively.
/// 2. Refinement — capture date / dimensions / duration read from inside each
///    file that has not been examined before, newest first.
///
/// Passing the previously known entries makes the scan incremental: files whose
/// path, size and modification date are unchanged keep their refined metadata
/// and are not reported again.
///
/// Cancelling the consuming task (or dropping the stream) cancels the scan.
nonisolated struct SourceScanner: Sendable {
    enum Event: Sendable {
        /// New or changed files. `found` = media files seen so far in this scan.
        case discovered([IndexEntry], found: Int)
        /// Enumeration is complete; `removedPaths` were known before but are gone now.
        case enumerationFinished(removedPaths: [String], found: Int)
        case refined([IndexEntry])
        /// Both phases ran to completion.
        case finished
        /// The root vanished or cannot be listed; nothing must be inferred about removals.
        case unreachable
    }

    var discoveryBatchInterval: Duration = .milliseconds(300)
    /// Every batch costs the consumer work proportional to the size of the
    /// index, so once a scan has found this many files batches come less often.
    var slowDiscoveryThreshold = 20_000
    var slowDiscoveryBatchInterval: Duration = .seconds(1)
    /// The very first batch is flushed early so something appears immediately.
    var firstBatchSize = 200
    /// Refined metadata is published after this long at first (the newest
    /// items, the ones on screen, come first), then at doubling intervals up
    /// to the limit: refinement runs for many minutes on a big drive, and each
    /// batch re-sorts part of the timeline on the main actor.
    var refinementBatchInterval: Duration = .seconds(1)
    var refinementBatchIntervalLimit: Duration = .seconds(8)
    var refinesMetadata = true
    /// External drives are I/O bound and spinning disks dislike parallel seeks, so stay narrow.
    var refinementWidth = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    func events(root: URL, sourceID: UUID, known: [String: IndexEntry] = [:]) -> AsyncStream<Event> {
        AsyncStream { continuation in
            // Utility priority: scanning must never outrank the thumbnail
            // decodes the user is actually waiting for.
            let task = Task.detached(priority: .utility) {
                await run(root: root, sourceID: sourceID, known: known, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(
        root: URL,
        sourceID: UUID,
        known: [String: IndexEntry],
        continuation: AsyncStream<Event>.Continuation
    ) async {
        let enumeration = await DriveIO.run(on: DriveIO.scan) { cancellation in
            enumerate(root: root, sourceID: sourceID, known: known, continuation: continuation, cancellation: cancellation)
        }
        switch enumeration {
        case .cancelled:
            return
        case .unreachable:
            continuation.yield(.unreachable)
        case .completed(let removedPaths, let found, let unrefined):
            continuation.yield(.enumerationFinished(removedPaths: removedPaths, found: found))
            if refinesMetadata, !unrefined.isEmpty {
                await refine(unrefined, root: root, continuation: continuation)
            }
            if !Task.isCancelled { continuation.yield(.finished) }
        }
    }

    // MARK: Phase 1

    private enum Enumeration: Sendable {
        case cancelled
        case unreachable
        case completed(removedPaths: [String], found: Int, unrefined: [IndexEntry])
    }

    /// Collects directories the enumerator failed to read. A class because the
    /// enumerator's error handler is an escaping closure.
    private final class FailureLog {
        var urls: [URL] = []
    }

    /// Synchronous on purpose: `FileManager.DirectoryEnumerator` cannot be
    /// iterated from async code, and every step may block on the drive.
    private func enumerate(
        root: URL,
        sourceID: UUID,
        known: [String: IndexEntry],
        continuation: AsyncStream<Event>.Continuation,
        cancellation: DriveIO.Cancellation
    ) -> Enumeration {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        let keySet = Set(keys)
        let failures = FailureLog()
        guard Self.isReachableDirectory(root),
              let enumerator = FileManager().enumerator(
                  at: root,
                  includingPropertiesForKeys: keys,
                  options: [.skipsHiddenFiles, .skipsPackageDescendants],
                  errorHandler: { url, _ in
                      failures.urls.append(url)
                      return true // keep going; one unreadable folder must not abort the scan
                  }
              )
        else { return .unreachable }

        var rootPrefix = root.path(percentEncoded: false)
        if !rootPrefix.hasSuffix("/") { rootPrefix += "/" }
        let rootPrefixLength = rootPrefix.utf8.count

        func relativePath(of url: URL) -> String? {
            let path = url.path(percentEncoded: false)
            if path.utf8.starts(with: rootPrefix.utf8) {
                return String(path.utf8.dropFirst(rootPrefixLength))
            }
            // The enumerator handed back a differently spelled path (symlinked
            // root, firmlinks); rebuild from the trailing components instead.
            let components = url.pathComponents
            guard enumerator.level > 0, components.count >= enumerator.level else { return nil }
            return components.suffix(enumerator.level).joined(separator: "/")
        }

        var kindByExtension: [String: MediaKind?] = [:]
        var seenKnownPaths = Set<String>()
        var unrefined: [IndexEntry] = []
        var batch: [IndexEntry] = []
        var found = 0
        var isFirstBatch = true
        let clock = ContinuousClock()
        var lastFlush = clock.now

        func visit(_ url: URL) {
            let name = url.lastPathComponent
            if MediaClassifier.shouldSkip(name: name) {
                // No-op for plain files; for directories it prunes the whole subtree.
                enumerator.skipDescendants()
                return
            }
            let ext = url.pathExtension.lowercased()
            let kind: MediaKind?
            if let cached = kindByExtension[ext] {
                kind = cached
            } else {
                kind = MediaClassifier.kind(forExtension: ext)
                kindByExtension[ext] = kind
            }
            // Checking the extension before touching resource values keeps the
            // cost of the (usually many) non-media files close to zero.
            guard let kind,
                  let values = try? url.resourceValues(forKeys: keySet),
                  values.isRegularFile == true,
                  let path = relativePath(of: url), !path.isEmpty
            else { return }

            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate ?? values.creationDate ?? .distantPast
            found += 1
            if DebugHooks.scanDelay > 0 { Thread.sleep(forTimeInterval: DebugHooks.scanDelay) }

            if let old = known[path] {
                seenKnownPaths.insert(path)
                if old.item.kind == kind, old.item.fileSize == size, old.item.modificationDate == modified {
                    if !old.isRefined { unrefined.append(old) }
                    return
                }
            }
            // Copying to a FAT/exFAT card resets the creation date to "now" but
            // preserves the modification date, so the earlier of the two is the
            // better stand-in for the capture date until phase 2 reads the real one.
            let created = values.creationDate ?? modified
            let entry = IndexEntry(
                item: MediaItem(
                    sourceID: sourceID,
                    relativePath: path,
                    kind: kind,
                    fileSize: size,
                    date: min(created, modified),
                    modificationDate: modified
                ),
                isRefined: false
            )
            batch.append(entry)
            unrefined.append(entry)
            // A slowed-down scan visits too few files per chunk to reach the check below.
            if DebugHooks.scanDelay > 0 { flushIfDue() }
        }

        func flushIfDue(force: Bool = false) {
            let now = clock.now
            let interval = found >= slowDiscoveryThreshold
                ? max(discoveryBatchInterval, slowDiscoveryBatchInterval)
                : discoveryBatchInterval
            let due = force
                || now - lastFlush >= interval
                || (isFirstBatch && batch.count >= firstBatchSize)
            guard due else { return }
            lastFlush = now
            // Empty batches still go out so the "found" counter keeps moving
            // during an incremental rescan where nothing is new.
            continuation.yield(.discovered(batch, found: found))
            if !batch.isEmpty { isFirstBatch = false }
            batch.removeAll(keepingCapacity: true)
        }

        var exhausted = false
        while !exhausted {
            if cancellation.isCancelled { return .cancelled }
            // Foundation hands out autoreleased URLs; drain them in chunks so
            // memory stays flat on very large drives.
            autoreleasepool {
                for _ in 0..<256 {
                    guard let next = enumerator.nextObject() else {
                        exhausted = true
                        return
                    }
                    if let url = next as? URL { visit(url) }
                }
            }
            flushIfDue()
        }
        if cancellation.isCancelled { return .cancelled }

        // An unplugged drive makes the enumerator simply stop early. Without
        // this check every file not yet visited would be reported as deleted.
        guard Self.isReachableDirectory(root) else { return .unreachable }
        if !batch.isEmpty { flushIfDue(force: true) }

        // Likewise, files below a folder that failed to list are unknown, not gone.
        let unreadablePrefixes = failures.urls.compactMap { url -> String? in
            guard let path = relativePath(of: url) else { return nil }
            return path.hasSuffix("/") ? path : path + "/"
        }
        let removed = known.keys.filter { path in
            !seenKnownPaths.contains(path) && !unreadablePrefixes.contains { path.hasPrefix($0) }
        }
        return .completed(removedPaths: removed, found: found, unrefined: unrefined)
    }

    /// A real `stat` every time. Deliberately not `url.resourceValues`: those
    /// are cached on the URL object, and off the main thread nothing ever
    /// clears that cache — a root that was a directory once would keep
    /// answering "still here" after the drive is gone.
    static func isReachableDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    // MARK: Phase 2

    private func refine(_ entries: [IndexEntry], root: URL, continuation: AsyncStream<Event>.Continuation) async {
        // Newest first: that is the end of the timeline people look at first.
        var pending = entries.sorted { $0.item.date > $1.item.date }.makeIterator()
        let clock = ContinuousClock()
        var lastFlush = clock.now
        var interval = refinementBatchInterval
        let limit = max(refinementBatchInterval, refinementBatchIntervalLimit)
        var batch: [IndexEntry] = []

        await withTaskGroup(of: IndexEntry?.self) { group in
            for _ in 0..<refinementWidth {
                guard let entry = pending.next() else { break }
                group.addTask { await MetadataReader.refine(entry, root: root) }
            }
            while let result = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if let result { batch.append(result) }
                if let entry = pending.next() {
                    group.addTask { await MetadataReader.refine(entry, root: root) }
                }
                if !batch.isEmpty, clock.now - lastFlush >= interval {
                    lastFlush = clock.now
                    interval = min(interval * 2, limit)
                    continuation.yield(.refined(batch))
                    batch.removeAll(keepingCapacity: true)
                }
            }
        }
        if !batch.isEmpty, !Task.isCancelled { continuation.yield(.refined(batch)) }
    }
}
