import Foundation
import Observation
import Synchronization

/// Keeps the edit recipe of every edited item, in the app's own Application
/// Support directory: one small JSON file per source, never anything on the drive.
///
/// A recipe belongs to the file as it was when it was edited: the entry records the
/// file's size and modification date, and a file that has changed since (replaced,
/// re-exported, touched by another app) simply shows unedited; its stale entry is
/// dropped the next time it is looked at.
///
/// Reads are synchronous and safe from any thread (a mutex guards the in-memory
/// copy), because thumbnail cache keys are computed wherever a request is made.
/// Writes go to disk in order on a private serial queue.
nonisolated final class EditStore: Sendable {
    static let shared = EditStore(
        directory: URL.applicationSupportDirectory
            .appending(path: "Shoebox", directoryHint: .isDirectory)
            .appending(path: "Edits", directoryHint: .isDirectory)
    )

    nonisolated struct Entry: Codable, Sendable, Equatable {
        var fileSize: Int64
        var modificationDate: Date
        var recipe: EditRecipe
    }

    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, Never>
    }

    private struct State {
        /// Entries by relative path, per source; a source is read from disk on first use.
        var sources: [UUID: [String: Entry]] = [:]
        var waiters: [String: [Waiter]] = [:]
        var nextWaiterID: UInt64 = 0
    }

    let directory: URL
    private let state = Mutex(State())
    private let writer = DispatchQueue(label: "com.feynmath.shoebox.edits", qos: .utility)

    init(directory: URL) {
        self.directory = directory
    }

    // MARK: Reading

    /// The recipe to apply to `item`, or nil when it is unedited (or its file changed since).
    /// A video's recipe holds its trim.
    func recipe(for item: MediaItem) -> EditRecipe? {
        let (entry, stale) = state.withLock { state -> (Entry?, Bool) in
            let entry = loadedEntries(&state, item.sourceID)[item.relativePath]
            guard let entry else { return (nil, false) }
            if Self.matches(entry, item) { return (entry, false) }
            state.sources[item.sourceID]?[item.relativePath] = nil
            return (nil, true)
        }
        if stale { persist(item.sourceID) }
        return entry?.recipe
    }

    /// The "Edited" flag: true when the item shows a recipe rather than its plain file.
    func isEdited(_ item: MediaItem) -> Bool {
        recipe(for: item) != nil
    }

    /// The trim of a trimmed video, nil for anything else.
    func trim(for item: MediaItem) -> VideoTrim? {
        guard item.kind == .video else { return nil }
        return recipe(for: item)?.trim
    }

    /// How long a video plays: its trimmed length when trimmed, else its own duration.
    func playbackDuration(of item: MediaItem) -> TimeInterval? {
        guard let trim = trim(for: item) else { return item.duration }
        return (item.duration.map(trim.clamped(toDuration:)) ?? trim).length
    }

    /// Identifies the current edit of `item` in cache keys; nil when unedited.
    func editKey(for item: MediaItem) -> String? {
        recipe(for: item)?.digest
    }

    // MARK: Writing

    /// Stores `recipe` for `item`. An identity recipe is the same as `revert`.
    func save(_ recipe: EditRecipe, for item: MediaItem) {
        guard !recipe.isEmpty else {
            revert(item)
            return
        }
        let entry = Entry(fileSize: item.fileSize, modificationDate: item.modificationDate, recipe: recipe)
        state.withLock { state in
            _ = loadedEntries(&state, item.sourceID)
            state.sources[item.sourceID, default: [:]][item.relativePath] = entry
        }
        persist(item.sourceID)
        didChange(item.id)
    }

    /// Revert to Original: forgets the item's recipe.
    func revert(_ item: MediaItem) {
        let removed = state.withLock { state in
            _ = loadedEntries(&state, item.sourceID)
            return state.sources[item.sourceID]?.removeValue(forKey: item.relativePath) != nil
        }
        guard removed else { return }
        persist(item.sourceID)
        didChange(item.id)
    }

    /// Suspends until the recipe of `itemID` is saved or reverted (or the task is cancelled).
    func waitForChange(of itemID: String) async {
        let id = state.withLock { state in
            state.nextWaiterID += 1
            return state.nextWaiterID
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = state.withLock { state in
                    if Task.isCancelled { return true }
                    state.waiters[itemID, default: []].append(Waiter(id: id, continuation: continuation))
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let waiter = state.withLock { state -> Waiter? in
                guard let index = state.waiters[itemID]?.firstIndex(where: { $0.id == id }) else { return nil }
                return state.waiters[itemID]?.remove(at: index)
            }
            waiter?.continuation.resume()
        }
    }

    /// Waits until every write issued so far is on disk (tests).
    func flush() async {
        await withCheckedContinuation { continuation in
            writer.async { continuation.resume() }
        }
    }

    // MARK: Private

    private static func matches(_ entry: Entry, _ item: MediaItem) -> Bool {
        entry.fileSize == item.fileSize
            && abs(entry.modificationDate.timeIntervalSince(item.modificationDate)) < 0.001
    }

    private func fileURL(for sourceID: UUID) -> URL {
        directory.appending(path: "\(sourceID.uuidString).json", directoryHint: .notDirectory)
    }

    private func loadedEntries(_ state: inout State, _ sourceID: UUID) -> [String: Entry] {
        if let entries = state.sources[sourceID] { return entries }
        // A few kilobytes from the app's own container.
        let entries = (try? Data(contentsOf: fileURL(for: sourceID)))
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        state.sources[sourceID] = entries
        return entries
    }

    private func persist(_ sourceID: UUID) {
        let entries = state.withLock { $0.sources[sourceID] ?? [:] }
        let url = fileURL(for: sourceID)
        let root = directory
        writer.async {
            if entries.isEmpty {
                try? FileManager.default.removeItem(at: url)
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let data = try? encoder.encode(entries) else { return }
            do {
                if !FileManager.default.fileExists(atPath: root.path(percentEncoded: false)) {
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    // File paths of the user's photos: like the source list, kept out of backups.
                    var folder = root
                    var values = URLResourceValues()
                    values.isExcludedFromBackup = true
                    try? folder.setResourceValues(values)
                }
                try data.write(to: url, options: .atomic)
            } catch {
                // Best effort: the edit still applies for this session.
            }
        }
    }

    private func didChange(_ itemID: String) {
        let waiters = state.withLock { $0.waiters.removeValue(forKey: itemID) ?? [] }
        for waiter in waiters { waiter.continuation.resume() }
        Task { @MainActor in EditActivity.shared.noteChange() }
    }
}

/// Lets SwiftUI views notice that some edit was saved or reverted (thumbnails then
/// re-check their own item's edit key).
@Observable
final class EditActivity {
    static let shared = EditActivity()

    private(set) var revision = 0

    private init() {}

    fileprivate func noteChange() {
        revision += 1
    }
}
