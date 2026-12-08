import Foundation
import Synchronization

/// The only code that changes files on a source: Duplicate, and the Recently
/// Deleted folder (move in, recover, delete permanently, purge).
///
/// Everything here is synchronous and may block on a slow drive, so `Library`
/// only calls it through `DriveIO`. Every function acts on one explicit user
/// request (or, for the purge, on items the user deleted 30 days ago).
nonisolated enum MediaFileOperations {
    /// What Recently Deleted remembers about a file, stored next to it as `record.json`.
    struct Record: Codable, Sendable, Equatable {
        var originalPath: String
        var deletionDate: Date
        var kind: MediaKind
        var date: Date
        var hasFloatingDate = false
        var isRefined = false
        var pixelWidth: Int?
        var pixelHeight: Int?
        var duration: TimeInterval?
    }

    static let recordName = "record.json"

    /// Held by everything that changes or lists a Recently Deleted folder.
    /// `DriveIO.media` is concurrent, and a scan's purge otherwise runs while
    /// a Delete is half done: it sees the new entry folder with its record but
    /// no file yet, removes it as a leftover, and the move then fails, or, if
    /// the file lands before the removal does, is deleted along with it.
    private static let recentlyDeletedLock = Mutex(())

    enum Failure: LocalizedError {
        case missing(String)
        case notMedia(String)

        var errorDescription: String? {
            switch self {
            case .missing(let name): "“\(name)” is no longer there."
            case .notMedia(let name): "“\(name)” isn't a photo or video."
            }
        }
    }

    // MARK: Duplicate

    /// "IMG_1.jpg" → "IMG_1 copy.jpg", then "IMG_1 copy 2.jpg", … as the Finder
    /// names duplicates. Duplicating a copy continues its numbering rather
    /// than piling up "copy copy".
    static func duplicateName(for filename: String, isTaken: (String) -> Bool) -> String {
        let (stem, ext) = split(filename)
        let base = stem.replacing(/\ copy(\ \d+)?$/, with: "")
        var number = 1
        while true {
            let suffix = number == 1 ? " copy" : " copy \(number)"
            let candidate = base + suffix + ext
            if !isTaken(candidate) { return candidate }
            number += 1
        }
    }

    /// Copies the file next to itself under `duplicateName`, keeping its
    /// creation and modification dates. Returns the copy's URL.
    static func duplicate(_ url: URL) throws -> URL {
        let manager = FileManager.default
        let folder = url.deletingLastPathComponent()
        let attributes = try manager.attributesOfItem(atPath: url.path(percentEncoded: false))
        while true {
            let name = duplicateName(for: url.lastPathComponent) { candidate in
                manager.fileExists(atPath: folder.appending(path: candidate, directoryHint: .notDirectory).path(percentEncoded: false))
            }
            let target = folder.appending(path: name, directoryHint: .notDirectory)
            do {
                try manager.copyItem(at: url, to: target)
            } catch CocoaError.fileWriteFileExists {
                continue // someone else took the name in between: try the next one
            }
            var dates: [FileAttributeKey: Any] = [:]
            dates[.creationDate] = attributes[.creationDate]
            dates[.modificationDate] = attributes[.modificationDate]
            try? manager.setAttributes(dates, ofItemAtPath: target.path(percentEncoded: false))
            return target
        }
    }

    // MARK: Recently Deleted

    static func recentlyDeletedFolder(in root: URL) -> URL {
        root.appending(path: RecentlyDeleted.folderName, directoryHint: .isDirectory)
    }

    /// Moves the file at `relativePath` into the source's Recently Deleted
    /// folder (a rename: the folder is on the same volume) and records where it
    /// came from. Returns the entry as it now is.
    static func moveToRecentlyDeleted(
        _ entry: IndexEntry,
        root: URL,
        sourceID: UUID,
        now: Date = .now
    ) throws -> DeletedMedia {
        try recentlyDeletedLock.withLock { _ throws -> DeletedMedia in
            let manager = FileManager.default
            let item = entry.item
            let source = root.appending(path: item.relativePath, directoryHint: .notDirectory)
            guard manager.fileExists(atPath: source.path(percentEncoded: false)) else { throw Failure.missing(item.filename) }

            let folder = recentlyDeletedFolder(in: root)
            let entryID = UUID().uuidString
            let entryFolder = folder.appending(path: entryID, directoryHint: .isDirectory)
            try manager.createDirectory(at: entryFolder, withIntermediateDirectories: true)
            let target = entryFolder.appending(path: item.filename, directoryHint: .notDirectory)
            let record = Record(
                originalPath: item.relativePath,
                deletionDate: now,
                kind: item.kind,
                date: item.date,
                hasFloatingDate: entry.hasFloatingDate,
                isRefined: entry.isRefined,
                pixelWidth: item.pixelWidth,
                pixelHeight: item.pixelHeight,
                duration: item.duration
            )
            do {
                // The record first: an entry folder holding a file but no record
                // would lose the way back.
                try encoder.encode(record).write(to: entryFolder.appending(path: recordName, directoryHint: .notDirectory), options: .atomic)
                try manager.moveItem(at: source, to: target)
            } catch {
                try? manager.removeItem(at: entryFolder)
                throw error
            }
            return deletedMedia(id: entryID, record: record, file: target, sourceID: sourceID)
        }
    }

    /// Everything in the source's Recently Deleted folder, newest deletion
    /// first. With `purgingBefore`, entries deleted before that date are
    /// removed for good instead of listed, and so are empty leftovers.
    static func listRecentlyDeleted(root: URL, sourceID: UUID, purgingBefore cutoff: Date? = nil) -> [DeletedMedia] {
        recentlyDeletedLock.withLock { _ -> [DeletedMedia] in
            let manager = FileManager.default
            let folder = recentlyDeletedFolder(in: root)
            guard let entryFolders = try? manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey], options: [.skipsHiddenFiles]
            ) else { return [] }

            var result: [DeletedMedia] = []
            for entryFolder in entryFolders {
                guard (try? entryFolder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
                guard let file = mediaFile(in: entryFolder) else {
                    if cutoff != nil { try? manager.removeItem(at: entryFolder) } // nothing left to recover
                    continue
                }
                let record = readRecord(in: entryFolder) ?? fallbackRecord(for: file, entryFolder: entryFolder)
                guard let record else { continue }
                if let cutoff, record.deletionDate < cutoff {
                    try? manager.removeItem(at: entryFolder)
                    continue
                }
                result.append(deletedMedia(id: entryFolder.lastPathComponent, record: record, file: file, sourceID: sourceID))
            }
            if cutoff != nil, result.isEmpty, (try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))?.isEmpty == true {
                try? manager.removeItem(at: folder)
            }
            return result.sorted { ($0.deletionDate, $0.id) > ($1.deletionDate, $1.id) }
        }
    }

    /// Puts the file back where it was (under a free name if that one has been
    /// taken since, recreating its folder if that is gone). Returns the index
    /// entry for it at its restored path.
    static func recover(_ deleted: DeletedMedia, root: URL) throws -> IndexEntry {
        try recentlyDeletedLock.withLock { _ throws -> IndexEntry in
            let manager = FileManager.default
            let entryFolder = recentlyDeletedFolder(in: root).appending(path: deleted.id, directoryHint: .isDirectory)
            guard let file = mediaFile(in: entryFolder) else { throw Failure.missing(deleted.filename) }
            let record = readRecord(in: entryFolder) ?? fallbackRecord(for: file, entryFolder: entryFolder)

            let original = root.appending(path: deleted.originalPath, directoryHint: .notDirectory)
            let folder = original.deletingLastPathComponent()
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            var target = original
            var number = 2
            while manager.fileExists(atPath: target.path(percentEncoded: false)) {
                let (stem, ext) = split(original.lastPathComponent)
                target = folder.appending(path: "\(stem) \(number)\(ext)", directoryHint: .notDirectory)
                number += 1
            }
            try manager.moveItem(at: file, to: target)
            try? manager.removeItem(at: entryFolder)

            let relativePath = (deleted.originalPath as NSString).deletingLastPathComponent
                .appendingPathComponentIfNeeded(target.lastPathComponent)
            var item = fileItem(at: target, relativePath: relativePath, sourceID: deleted.sourceID, record: record)
                ?? deleted.item
            if item.relativePath != relativePath {
                item = MediaItem(
                    sourceID: deleted.sourceID, relativePath: relativePath, kind: item.kind, fileSize: item.fileSize,
                    date: item.date, modificationDate: item.modificationDate,
                    pixelWidth: item.pixelWidth, pixelHeight: item.pixelHeight, duration: item.duration
                )
            }
            return IndexEntry(item: item, isRefined: record?.isRefined ?? false, hasFloatingDate: record?.hasFloatingDate ?? false)
        }
    }

    static func deletePermanently(_ deleted: DeletedMedia, root: URL) throws {
        try recentlyDeletedLock.withLock { _ throws in
            let entryFolder = recentlyDeletedFolder(in: root).appending(path: deleted.id, directoryHint: .isDirectory)
            try FileManager.default.removeItem(at: entryFolder)
        }
    }

    // MARK: Helpers

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// ("IMG_1", ".jpg"); a name without extension (or a dot file) has ext "".
    private static func split(_ filename: String) -> (stem: String, ext: String) {
        let ext = (filename as NSString).pathExtension
        guard !ext.isEmpty, filename.count > ext.count + 1 else { return (filename, "") }
        return (String(filename.dropLast(ext.count + 1)), "." + ext)
    }

    private static func readRecord(in entryFolder: URL) -> Record? {
        guard let data = try? Data(contentsOf: entryFolder.appending(path: recordName, directoryHint: .notDirectory)) else { return nil }
        return try? decoder.decode(Record.self, from: data)
    }

    /// An entry whose record went missing: recoverable to the source root, dated by its folder.
    private static func fallbackRecord(for file: URL, entryFolder: URL) -> Record? {
        guard let kind = MediaClassifier.kind(forExtension: file.pathExtension.lowercased()) else { return nil }
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        let folderValues = try? entryFolder.resourceValues(forKeys: [.creationDateKey])
        let modified = values?.contentModificationDate ?? .now
        return Record(
            originalPath: file.lastPathComponent,
            deletionDate: folderValues?.creationDate ?? .now,
            kind: kind,
            date: modified
        )
    }

    /// The one media file in an entry folder.
    private static func mediaFile(in entryFolder: URL) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: entryFolder.path(percentEncoded: false))) ?? []
        return names
            .filter { $0 != recordName && !$0.hasPrefix(".") }
            .sorted()
            .first
            .map { entryFolder.appending(path: $0, directoryHint: .notDirectory) }
    }

    private static func deletedMedia(id: String, record: Record, file: URL, sourceID: UUID) -> DeletedMedia {
        let relativePath = "\(RecentlyDeleted.folderName)/\(id)/\(file.lastPathComponent)"
        let item = fileItem(at: file, relativePath: relativePath, sourceID: sourceID, record: record)
            ?? MediaItem(sourceID: sourceID, relativePath: relativePath, kind: record.kind, fileSize: 0,
                         date: record.date, modificationDate: record.date)
        return DeletedMedia(id: id, sourceID: sourceID, originalPath: record.originalPath, deletionDate: record.deletionDate, item: item)
    }

    /// A media item for the file as it is on disk, with what the record knows on top.
    private static func fileItem(at url: URL, relativePath: String, sourceID: UUID, record: Record?) -> MediaItem? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey]),
              let kind = record?.kind ?? MediaClassifier.kind(forExtension: url.pathExtension.lowercased())
        else { return nil }
        let modified = values.contentModificationDate ?? values.creationDate ?? .distantPast
        return MediaItem(
            sourceID: sourceID,
            relativePath: relativePath,
            kind: kind,
            fileSize: Int64(values.fileSize ?? 0),
            date: record?.date ?? min(values.creationDate ?? modified, modified),
            modificationDate: modified,
            pixelWidth: record?.pixelWidth,
            pixelHeight: record?.pixelHeight,
            duration: record?.duration
        )
    }
}

private extension String {
    /// `NSString.appendingPathComponent`, except that the root folder ("") adds no slash.
    nonisolated func appendingPathComponentIfNeeded(_ component: String) -> String {
        isEmpty ? component : (self as NSString).appendingPathComponent(component)
    }
}
