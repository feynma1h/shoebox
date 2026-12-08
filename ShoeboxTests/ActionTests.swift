import Foundation
import Synchronization
import Testing
@testable import Shoebox

/// Duplicate, Delete (Recently Deleted), Recover and the 30-day purge, at the
/// file level and through `Library`.
struct ActionTests {
    // MARK: Naming

    @Test func duplicateNamesFollowTheFinder() {
        func name(_ filename: String, taken: Set<String> = []) -> String {
            MediaFileOperations.duplicateName(for: filename) { taken.contains($0) }
        }
        #expect(name("IMG_0001.JPG") == "IMG_0001 copy.JPG")
        #expect(name("IMG_0001.JPG", taken: ["IMG_0001 copy.JPG"]) == "IMG_0001 copy 2.JPG")
        #expect(name("IMG_0001.JPG", taken: ["IMG_0001 copy.JPG", "IMG_0001 copy 2.JPG"]) == "IMG_0001 copy 3.JPG")
        // A copy of a copy continues the numbering.
        #expect(name("IMG_0001 copy.JPG", taken: ["IMG_0001 copy.JPG"]) == "IMG_0001 copy 2.JPG")
        #expect(name("IMG_0001 copy 2.JPG", taken: ["IMG_0001 copy.JPG", "IMG_0001 copy 2.JPG"]) == "IMG_0001 copy 3.JPG")
        // "copy" inside a name is left alone; so are other dots.
        #expect(name("copycat.jpg") == "copycat copy.jpg")
        #expect(name("trip.2024.mov") == "trip.2024 copy.mov")
        #expect(name("README") == "README copy")
        #expect(name("Trip to Åre.heic") == "Trip to Åre copy.heic")
    }

    @Test func duplicateKeepsDatesAndContents() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try fixture.writeImage("Album/a.jpg", exifDate: "2019:05:01 09:00:00")
        let created = Date(timeIntervalSince1970: 1_500_000_000)
        let modified = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes(
            [.creationDate: created, .modificationDate: modified], ofItemAtPath: original.path(percentEncoded: false)
        )

        let first = try MediaFileOperations.duplicate(original)
        let second = try MediaFileOperations.duplicate(original)
        #expect(first.lastPathComponent == "a copy.jpg")
        #expect(second.lastPathComponent == "a copy 2.jpg")
        #expect(try Data(contentsOf: first) == Data(contentsOf: original))
        let values = try first.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        #expect(values.contentModificationDate == modified)
        #expect(values.creationDate == created)
    }

    // MARK: Recently Deleted (files)

    @Test func recentlyDeletedMovesRecoversAndPurges() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("2019/a.jpg")
        try fixture.writeImage("2019/b.jpg")
        let sourceID = UUID()
        let entryA = IndexEntry(item: makeItem(sourceID, "2019/a.jpg", date: 100), isRefined: true)
        let entryB = IndexEntry(item: makeItem(sourceID, "2019/b.jpg", date: 200), isRefined: false)
        let now = Date.now

        let deletedA = try MediaFileOperations.moveToRecentlyDeleted(entryA, root: fixture.drive, sourceID: sourceID, now: now)
        let old = now.addingTimeInterval(-31 * 86_400)
        _ = try MediaFileOperations.moveToRecentlyDeleted(entryB, root: fixture.drive, sourceID: sourceID, now: old)

        // Moved, not copied; the record remembers where it came from.
        #expect(!FileManager.default.fileExists(atPath: fixture.url("2019/a.jpg").path(percentEncoded: false)))
        #expect(deletedA.originalPath == "2019/a.jpg")
        #expect(deletedA.item.relativePath.hasPrefix(".Shoebox Recently Deleted/"))
        #expect(FileManager.default.fileExists(atPath: fixture.url(deletedA.item.relativePath).path(percentEncoded: false)))
        #expect(deletedA.daysRemaining(now: now) == 30)
        #expect(deletedA.daysRemaining(now: now.addingTimeInterval(29.5 * 86_400)) == 1)

        var listed = MediaFileOperations.listRecentlyDeleted(root: fixture.drive, sourceID: sourceID)
        #expect(listed.map(\.originalPath) == ["2019/a.jpg", "2019/b.jpg"]) // newest deletion first
        #expect(listed.first?.item.date == entryA.item.date)

        // Purge removes only what is past 30 days.
        listed = MediaFileOperations.listRecentlyDeleted(root: fixture.drive, sourceID: sourceID, purgingBefore: now.addingTimeInterval(-30 * 86_400))
        #expect(listed.map(\.originalPath) == ["2019/a.jpg"])
        #expect(MediaFileOperations.listRecentlyDeleted(root: fixture.drive, sourceID: sourceID).count == 1)

        // Recover: back in place (its folder recreated if need be), entry folder gone.
        try FileManager.default.removeItem(at: fixture.url("2019"))
        let restored = try MediaFileOperations.recover(try #require(listed.first), root: fixture.drive)
        #expect(restored.item.relativePath == "2019/a.jpg")
        #expect(restored.item.id == entryA.item.id)
        #expect(restored.isRefined)
        #expect(FileManager.default.fileExists(atPath: fixture.url("2019/a.jpg").path(percentEncoded: false)))
        #expect(MediaFileOperations.listRecentlyDeleted(root: fixture.drive, sourceID: sourceID, purgingBefore: old).isEmpty)
        // An empty Recently Deleted folder is tidied away.
        #expect(!FileManager.default.fileExists(atPath: fixture.url(".Shoebox Recently Deleted").path(percentEncoded: false)))
    }

    @Test func recoverPicksAFreeNameWhenTheOriginalIsTaken() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("a.jpg")
        let sourceID = UUID()
        let entry = IndexEntry(item: makeItem(sourceID, "a.jpg", date: 1), isRefined: false)
        let deleted = try MediaFileOperations.moveToRecentlyDeleted(entry, root: fixture.drive, sourceID: sourceID)
        try fixture.writeImage("a.jpg") // a new file under the old name

        let restored = try MediaFileOperations.recover(deleted, root: fixture.drive)
        #expect(restored.item.relativePath == "a 2.jpg")
        #expect(FileManager.default.fileExists(atPath: fixture.url("a 2.jpg").path(percentEncoded: false)))
    }

    @Test func deletePermanentlyRemovesTheFile() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("a.jpg")
        let sourceID = UUID()
        let entry = IndexEntry(item: makeItem(sourceID, "a.jpg", date: 1), isRefined: false)
        let deleted = try MediaFileOperations.moveToRecentlyDeleted(entry, root: fixture.drive, sourceID: sourceID)
        try MediaFileOperations.deletePermanently(deleted, root: fixture.drive)
        #expect(!FileManager.default.fileExists(atPath: fixture.url(deleted.item.relativePath).path(percentEncoded: false)))
        #expect(MediaFileOperations.listRecentlyDeleted(root: fixture.drive, sourceID: sourceID).isEmpty)
    }

    @Test func scannerIgnoresRecentlyDeleted() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("keep.jpg")
        try fixture.writeImage(".Shoebox Recently Deleted/1234/gone.jpg")
        try fixture.write(".Shoebox Recently Deleted/1234/record.json")
        #expect(MediaClassifier.shouldSkip(name: ".Shoebox Recently Deleted"))

        let outcome = await ScanOutcome.run(root: fixture.drive, sourceID: UUID())
        #expect(outcome.paths == ["keep.jpg"])
    }

    // MARK: Through the library

    private final class Context {
        let fixture: Fixture
        let suiteName = "shoebox-tests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() throws {
            fixture = try Fixture()
            defaults = try #require(UserDefaults(suiteName: suiteName))
        }

        func makeLibrary() -> Library {
            Library(defaults: defaults, storage: .contained(in: fixture.storage), observesStorageChanges: false)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
            fixture.cleanUp()
        }
    }

    @Test func libraryActionsUpdateTheIndexWithoutARescan() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.fixture.writeImage("2019/a.jpg", exifDate: "2019:05:01 09:00:00")
        try context.fixture.writeImage("2019/b.jpg", exifDate: "2019:06:01 09:00:00")
        let library = context.makeLibrary()
        await library.bootstrap()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        #expect(library.writeAccess(for: source.id) == .allowed)
        let a = try #require(library.items(in: .everything).first { $0.filename == "a.jpg" })

        // Duplicate: indexed at once, same capture date, so it sorts next to the
        // original (ties are broken by path, and " " sorts before ".").
        var revision = library.revision
        let copy = try await library.duplicate(a)
        #expect(library.revision > revision)
        #expect(copy.relativePath == "2019/a copy.jpg")
        #expect(library.items(in: .everything).map(\.filename) == ["a copy.jpg", "a.jpg", "b.jpg"])
        #expect(library.indexEntry(for: copy)?.isRefined == true)

        // Delete: gone from the grid, listed in Recently Deleted.
        revision = library.revision
        try await library.moveToRecentlyDeleted(a)
        #expect(library.revision > revision)
        #expect(library.items(in: .everything).map(\.filename) == ["a copy.jpg", "b.jpg"])
        let deleted = try #require(library.recentlyDeletedItems.first)
        #expect(deleted.originalPath == "2019/a.jpg")
        #expect(library.subfolders(of: source.id, path: "").map(\.name) == ["2019"])

        // A rescan neither brings it back nor indexes the Recently Deleted folder.
        library.rescan(source.id)
        await library.waitUntilIdle()
        #expect(library.items(in: .everything).map(\.filename) == ["a copy.jpg", "b.jpg"])
        #expect(library.recentlyDeletedItems.map(\.id) == [deleted.id])

        // Recover: back with its old identity.
        let recovered = try await library.recover(deleted)
        #expect(recovered.id == a.id)
        #expect(library.items(in: .everything).map(\.filename) == ["a copy.jpg", "a.jpg", "b.jpg"])
        #expect(library.recentlyDeletedItems.isEmpty)

        // Delete permanently.
        try await library.moveToRecentlyDeleted(copy)
        let second = try #require(library.recentlyDeletedItems.first)
        try await library.deletePermanently(second)
        #expect(library.recentlyDeletedItems.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: context.fixture.url("2019/a copy.jpg").path(percentEncoded: false)))

        // The relaunched library finds Recently Deleted state and the index as left.
        try await library.moveToRecentlyDeleted(a)
        let relaunched = context.makeLibrary()
        await relaunched.bootstrap()
        await relaunched.waitUntilIdle()
        #expect(relaunched.items(in: .everything).map(\.filename) == ["b.jpg"])
        #expect(relaunched.recentlyDeletedItems.map(\.originalPath) == ["2019/a.jpg"])
    }

    @Test func deleteDuringAScanDoesNotComeBack() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        for index in 0..<40 {
            try context.fixture.writeImage(String(format: "pics/%03d.jpg", index), exifDate: "2020:01:01 09:00:\(String(format: "%02d", index))")
        }
        let library = context.makeLibrary()
        await library.bootstrap()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let victim = try #require(library.items(in: .everything).first)

        // Start a fresh scan (which re-reads every file's metadata) and delete mid-way.
        library.rescan(source.id)
        try await library.moveToRecentlyDeleted(victim)
        await library.waitUntilIdle()
        #expect(!library.items(in: .everything).contains { $0.id == victim.id })
        #expect(library.items(in: .everything).count == 39)
    }

    /// A scan starts with a purge of Recently Deleted; it must not take a
    /// Delete's entry folder for an empty leftover while the file is moving in.
    @Test func purgeDuringDeletesLeavesThemAlone() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let sourceID = UUID()
        let entries = try (0..<40).map { index in
            let path = String(format: "pics/%03d.jpg", index)
            try fixture.writeImage(path)
            return IndexEntry(item: makeItem(sourceID, path, date: 1), isRefined: false)
        }
        let root = fixture.drive
        let failures = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: entries.count * 2) { @Sendable index in
            if index.isMultiple(of: 2) {
                do {
                    _ = try MediaFileOperations.moveToRecentlyDeleted(entries[index / 2], root: root, sourceID: sourceID)
                } catch {
                    failures.withLock { $0 += 1 }
                }
            } else {
                _ = MediaFileOperations.listRecentlyDeleted(root: root, sourceID: sourceID, purgingBefore: .distantPast)
            }
        }
        #expect(failures.withLock { $0 } == 0)
        #expect(MediaFileOperations.listRecentlyDeleted(root: root, sourceID: sourceID).count == entries.count)
    }

    @Test func purgeRunsWhenASourceIsScanned() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.fixture.writeImage("a.jpg")
        try context.fixture.writeImage("b.jpg")
        let sourceID = UUID()
        _ = try MediaFileOperations.moveToRecentlyDeleted(
            IndexEntry(item: makeItem(sourceID, "a.jpg", date: 1), isRefined: false),
            root: context.fixture.drive, sourceID: sourceID, now: .now.addingTimeInterval(-40 * 86_400)
        )
        _ = try MediaFileOperations.moveToRecentlyDeleted(
            IndexEntry(item: makeItem(sourceID, "b.jpg", date: 1), isRefined: false),
            root: context.fixture.drive, sourceID: sourceID, now: .now.addingTimeInterval(-2 * 86_400)
        )
        let library = context.makeLibrary()
        await library.bootstrap()
        _ = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        #expect(library.recentlyDeletedItems.map(\.originalPath) == ["b.jpg"])
        #expect(library.recentlyDeletedItems.first?.daysRemaining() == 28)
        #expect(library.items(in: .everything).isEmpty)
    }

    @Test func pickingTheFolderAgainGrantsWriteAccess() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.fixture.writeImage("a.jpg")
        let other = context.fixture.base.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)

        // A source as saved by a read-only build: no write grant recorded.
        let storage = LibraryStorage.contained(in: context.fixture.storage)
        let legacy = MediaSource(
            id: UUID(), name: "drive", bookmark: try SourceAccess.makeBookmark(for: context.fixture.drive),
            dateAdded: .now, hasWriteGrant: false
        )
        SourceListStore(file: storage.sourcesFile).save([legacy])
        let library = context.makeLibrary()
        await library.bootstrap()
        await library.waitUntilIdle()
        #if os(macOS)
        #expect(library.writeAccess(for: legacy.id) == .needsGrant)
        #expect(library.sourcesAwaitingWriteGrantPrompt.map(\.id) == [legacy.id])
        let item = try #require(library.items(in: .everything).first)
        await #expect(throws: MediaActionError.self) { try await library.duplicate(item) }

        // Asked once: not offered again, even after a relaunch.
        library.markAskedForWriteGrant(legacy.id)
        #expect(library.sourcesAwaitingWriteGrantPrompt.isEmpty)

        // Another folder is refused; the source's own folder grants access.
        await #expect(throws: LibraryError.self) { try await library.grantWriteAccess(to: legacy.id, pickedFolder: other) }
        #expect(library.writeAccess(for: legacy.id) == .needsGrant)
        #endif
        try await library.grantWriteAccess(to: legacy.id, pickedFolder: context.fixture.drive)
        #expect(library.writeAccess(for: legacy.id) == .allowed)
        #expect(SourceListStore(file: storage.sourcesFile).load()?.first?.hasWriteGrant == true)
        #expect(SourceListStore(file: storage.sourcesFile).load()?.first?.didAskForWriteGrant == true)
    }

    @Test func legacySourcesDecodeWithoutAWriteGrant() throws {
        let json = #"[{"id":"\#(UUID().uuidString)","name":"Old","bookmark":"","dateAdded":0}]"#
        let sources = try JSONDecoder().decode([MediaSource].self, from: Data(json.utf8))
        #expect(sources.first?.hasWriteGrant == false)
        #expect(sources.first?.didAskForWriteGrant == false)
        let roundTrip = try JSONDecoder().decode([MediaSource].self, from: JSONEncoder().encode(sources))
        #expect(roundTrip == sources)
    }
}
