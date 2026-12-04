import Foundation
import Testing
@testable import Shoebox

/// End-to-end tests of the `Library` facade against a temp "drive", with
/// injected storage and UserDefaults so nothing touches the real app state.
/// (UserDefaults is only involved in migrating a pre-file source list.)
struct LibraryTests {
    private final class Context {
        let fixture: Fixture
        let suiteName = "shoebox-tests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() throws {
            fixture = try Fixture()
            defaults = try #require(UserDefaults(suiteName: suiteName))
        }

        func makeLibrary(scanner: SourceScanner = SourceScanner()) -> Library {
            Library(
                defaults: defaults,
                storage: .contained(in: fixture.storage),
                scanner: scanner,
                observesStorageChanges: false
            )
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
            fixture.cleanUp()
        }

        func populate() throws {
            try fixture.writeImage("2019/a.jpg", exifDate: "2019:05:01 09:00:00")
            try fixture.writeImage("2019/b.jpg", exifDate: "2019:06:01 09:00:00")
            try fixture.writeImage("2021/Trip/c.jpg", width: 640, height: 480, exifDate: "2021:01:01 09:00:00", camera: true)
            try fixture.write("2021/Trip/clip.mov")
            try fixture.write("notes.txt")
            try fixture.writeImage(".Trashes/x.jpg")
        }
    }

    @Test func addScanQueryAndDeduplicate() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        await library.bootstrap()
        #expect(library.sources.isEmpty)
        let revisionBefore = library.revision

        let source = try await library.addSource(at: context.fixture.drive)
        #expect(source.name == "drive")
        guard case .scanning = library.status(of: source.id) else {
            Issue.record("expected scanning right after adding, got \(library.status(of: source.id))")
            return
        }
        await library.waitUntilIdle()

        #expect(library.status(of: source.id) == .connected)
        #expect(library.revision > revisionBefore)
        let all = library.items(in: .everything)
        #expect(all.map(\.filename).sorted() == ["a.jpg", "b.jpg", "c.jpg", "clip.mov"])
        #expect(Array(all.map(\.filename).prefix(3)) == ["a.jpg", "b.jpg", "c.jpg"]) // EXIF order
        #expect(library.items(in: .source(source.id), filter: .videos).map(\.filename) == ["clip.mov"])
        #expect(library.itemCount(in: .folder(sourceID: source.id, path: "2021", recursive: true)) == 2)
        #expect(library.items(in: .folder(sourceID: source.id, path: "2021", recursive: false)).isEmpty)
        #expect(library.subfolders(of: source.id, path: "").map(\.name) == ["2019", "2021"])
        #expect(library.subfolders(of: source.id, path: "").map(\.itemCount) == [2, 2])
        #expect(library.subfolders(of: source.id, path: "2021").first?.path == "2021/Trip")

        let item = try #require(all.first { $0.filename == "c.jpg" })
        #expect(item.pixelWidth == 640)
        let url = try #require(library.url(for: item))
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        #expect(library.rootURL(of: source.id) != nil)

        // Same folder again (even spelled differently) → same source, no rescan state change.
        let again = try await library.addSource(at: context.fixture.drive.appending(path: "2019/../", directoryHint: .isDirectory))
        #expect(again.id == source.id)
        #expect(library.sources.count == 1)

        // Not a folder → error, nothing added.
        await #expect(throws: LibraryError.self) {
            try await library.addSource(at: context.fixture.url("notes.txt"))
        }
        #expect(library.sources.count == 1)
    }

    @Test func thumbnailsDetailsAndCacheManagement() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let item = try #require(library.items(in: .source(source.id)).first { $0.filename == "c.jpg" })

        #expect(library.cachedThumbnail(for: item, maxPixelSize: 256) == nil)
        let thumbnail = try #require(await library.thumbnail(for: item, maxPixelSize: 256))
        #expect(max(thumbnail.width, thumbnail.height) == 256)
        #expect(library.cachedThumbnail(for: item, maxPixelSize: 256) === thumbnail)
        #expect(await library.cacheSizeInBytes() > 0)

        let details = await library.details(for: item)
        #expect(details.pixelWidth == 640 && details.pixelHeight == 480)
        #expect(details.cameraMake == "Shoebox")
        #expect(details.cameraModel == "Fixture Cam")
        #expect(details.lensModel == "Test Lens 35mm")
        #expect(details.focalLength == 35)
        #expect(details.aperture == 2.8)
        #expect(details.exposureTime == 0.004)
        #expect(details.iso == 400)
        #expect(details.latitude == -33.5)
        #expect(details.longitude == -70.25)
        #expect(details.captureDate == item.date)
        #expect(details.colorProfile != nil)

        await library.clearCaches()
        #expect(await library.cacheSizeInBytes() == 0)
        #expect(library.cachedThumbnail(for: item, maxPixelSize: 256) == nil)
        // Clearing caches leaves the index alone.
        #expect(library.items(in: .everything).count == 4)
    }

    @Test func disconnectedSourceHidesItemsAndReconnects() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let item = try #require(library.items(in: .everything).first)
        #expect(library.items(in: .everything).count == 4)

        // "Unplug" the drive.
        let parked = context.fixture.base.appending(path: "unplugged", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: context.fixture.drive, to: parked)
        let revision = library.revision
        // The check runs off the main actor, so its result has to be awaited.
        // (Exactly one check: a bookmark follows a folder that was merely
        // moved, so a second look would "find the drive" at its parking place.)
        await library.refreshAvailabilityAndWait()

        #expect(library.status(of: source.id) == .disconnected)
        #expect(library.revision > revision)
        #expect(library.items(in: .everything).isEmpty)
        #expect(library.items(in: .source(source.id)).isEmpty)
        #expect(library.subfolders(of: source.id, path: "").isEmpty)
        #expect(library.url(for: item) == nil)
        #expect(library.rootURL(of: source.id) == nil)
        #expect(await library.thumbnail(for: item, maxPixelSize: 256) == nil)
        #expect(library.sources.count == 1) // still listed

        // Plug it back in, with one more photo on it.
        try FileManager.default.moveItem(at: parked, to: context.fixture.drive)
        try context.fixture.writeImage("2022/new.jpg")
        await library.refreshAvailabilityAndWait()
        // Known items are back immediately, before the rescan finishes.
        #expect(library.items(in: .everything).count == 4)
        await library.waitUntilIdle()
        #expect(library.status(of: source.id) == .connected)
        #expect(library.items(in: .everything).count == 5)
        #expect(library.url(for: item) != nil)
    }

    @Test func rescanPicksUpChanges() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()

        try FileManager.default.removeItem(at: context.fixture.url("2019/a.jpg"))
        try context.fixture.writeImage("2023/fresh.png", type: .png)
        library.rescan(source.id)
        // Rescanning twice in a row cancels the first scan cleanly.
        library.rescan(source.id)
        await library.waitUntilIdle()

        #expect(library.status(of: source.id) == .connected)
        #expect(library.items(in: .everything).map(\.filename).sorted() == ["b.jpg", "c.jpg", "clip.mov", "fresh.png"])
        #expect(library.subfolders(of: source.id, path: "").map(\.name) == ["2019", "2021", "2023"])
    }

    @Test func relaunchRestoresSourcesFromSnapshotThenRescansIncrementally() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let first = context.makeLibrary()
        let source = try await first.addSource(at: context.fixture.drive)
        await first.waitUntilIdle()
        let refined = try #require(first.items(in: .everything).first { $0.filename == "a.jpg" })
        let store = IndexStore(directory: context.fixture.storage.appending(path: "Index"))
        #expect(await store.load(source.id)?.count == 4)

        // Change the drive while "the app is not running".
        try FileManager.default.removeItem(at: context.fixture.url("2019/b.jpg"))
        try context.fixture.writeImage("2024/added.jpg")

        // The relaunched library never reads metadata, so any EXIF-derived
        // value it reports can only have come from the snapshot.
        var noRefinement = SourceScanner()
        noRefinement.refinesMetadata = false
        let second = context.makeLibrary(scanner: noRefinement)
        await second.bootstrap()
        #expect(second.sources.map(\.id) == [source.id])
        await second.waitUntilIdle()

        #expect(second.status(of: source.id) == .connected)
        let items = second.items(in: .everything)
        #expect(items.map(\.filename).sorted() == ["a.jpg", "added.jpg", "c.jpg", "clip.mov"])
        #expect(items.first { $0.filename == "a.jpg" } == refined)
        #expect(items.first { $0.filename == "c.jpg" }?.pixelWidth == 640)
        #expect(items.first { $0.filename == "added.jpg" }?.pixelWidth == nil)
        // The snapshot was rewritten to match.
        #expect(await store.load(source.id)?.count == 4)
        #expect(await store.load(source.id)?.contains { $0.item.filename == "added.jpg" && !$0.isRefined } == true)
    }

    @Test func corruptSnapshotFallsBackToFullScan() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let first = context.makeLibrary()
        let source = try await first.addSource(at: context.fixture.drive)
        await first.waitUntilIdle()

        let store = IndexStore(directory: context.fixture.storage.appending(path: "Index"))
        try Data("definitely not an index".utf8).write(to: store.fileURL(for: source.id))

        let second = context.makeLibrary()
        await second.bootstrap()
        await second.waitUntilIdle()
        #expect(second.items(in: .everything).count == 4)
        #expect(await store.load(source.id)?.count == 4)
    }

    @Test func removingASourceDeletesItsItemsSnapshotAndThumbnails() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let item = try #require(library.items(in: .everything).first { $0.kind == .photo })
        _ = await library.thumbnail(for: item, maxPixelSize: 256)
        let store = IndexStore(directory: context.fixture.storage.appending(path: "Index"))
        let snapshot = store.fileURL(for: source.id).path(percentEncoded: false)
        #expect(FileManager.default.fileExists(atPath: snapshot))
        #expect(await library.cacheSizeInBytes() > 0)

        let revision = library.revision
        library.removeSource(source.id)
        #expect(library.sources.isEmpty)
        #expect(library.items(in: .everything).isEmpty)
        #expect(library.revision > revision)
        #expect(library.status(of: source.id) == .disconnected)
        await library.waitUntilIdle()

        #expect(!FileManager.default.fileExists(atPath: snapshot))
        #expect(await library.cacheSizeInBytes() == 0)

        // And it stays removed after a relaunch.
        let relaunched = context.makeLibrary()
        await relaunched.bootstrap()
        #expect(relaunched.sources.isEmpty)
    }

    @Test func removingWhileScanningLeavesNothingBehind() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        library.removeSource(source.id) // scan has not even started yet
        await library.waitUntilIdle()

        #expect(library.items(in: .everything).isEmpty)
        #expect(library.statuses.isEmpty)
        let store = IndexStore(directory: context.fixture.storage.appending(path: "Index"))
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: source.id).path(percentEncoded: false)))
    }

    @Test func neverWritesIntoTheSourceFolder() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        func listing() throws -> [String] {
            try FileManager.default.subpathsOfDirectory(atPath: context.fixture.drive.path(percentEncoded: false)).sorted()
        }
        let before = try listing()

        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        for item in library.items(in: .everything) {
            _ = await library.thumbnail(for: item, maxPixelSize: 256)
            _ = await library.details(for: item)
        }
        library.rescan(source.id)
        await library.waitUntilIdle()

        #expect(try listing() == before)
    }

    // MARK: Duplicate / overlapping sources

    @Test func reAddingADisconnectedSourceReconnectsItInsteadOfDuplicating() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()

        // Unplug; the library notices.
        let parked = context.fixture.base.appending(path: "unplugged", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: context.fixture.drive, to: parked)
        await library.refreshAvailabilityAndWait()
        #expect(library.status(of: source.id) == .disconnected)

        // Re-insert without any mount event (iOS, app frontmost): the source
        // still reads as disconnected when the user picks the folder again.
        try FileManager.default.moveItem(at: parked, to: context.fixture.drive)
        #expect(library.status(of: source.id) == .disconnected)
        let again = try await library.addSource(at: context.fixture.drive)

        #expect(again.id == source.id)
        #expect(library.sources.count == 1)
        #expect(library.status(of: source.id) != .disconnected)
        await library.waitUntilIdle()
        #expect(library.status(of: source.id) == .connected)
        #expect(library.items(in: .everything).count == 4)

        // And nothing was persisted twice.
        let relaunched = context.makeLibrary()
        await relaunched.bootstrap()
        #expect(relaunched.sources.map(\.id) == [source.id])
    }

    @Test func addingAFolderInsideASourceReturnsThatSource() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()

        let inner = context.fixture.drive.appending(path: "2021/Trip", directoryHint: .isDirectory)
        let again = try await library.addSource(at: inner)
        #expect(again.id == source.id)
        #expect(library.sources.count == 1)
        await library.waitUntilIdle()
        #expect(library.items(in: .everything).count == 4)

        // A sibling whose name merely starts the same way is not "inside".
        let sibling = context.fixture.base.appending(path: "drive2", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        let other = try await library.addSource(at: sibling)
        #expect(other.id != source.id)
        #expect(library.sources.count == 2)
        await library.waitUntilIdle()
    }

    @Test func addingAParentOfASourceNeverShowsItemsTwice() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let inner = try await library.addSource(at: context.fixture.drive.appending(path: "2021", directoryHint: .isDirectory))
        await library.waitUntilIdle()
        #expect(library.items(in: .everything).count == 2)

        let outer = try await library.addSource(at: context.fixture.drive)
        #expect(outer.id != inner.id)
        await library.waitUntilIdle()
        #expect(library.sources.count == 2)

        // Each file once in the timeline, taken from the outer source …
        let everything = library.items(in: .everything)
        #expect(everything.map(\.filename).sorted() == ["a.jpg", "b.jpg", "c.jpg", "clip.mov"])
        #expect(everything.allSatisfy { $0.sourceID == outer.id })
        #expect(library.items(in: .everything, filter: .videos).count == 1)
        // … while the inner source still works as a shortcut to its folder.
        #expect(library.items(in: .source(inner.id)).map(\.filename).sorted() == ["c.jpg", "clip.mov"])
        #expect(library.subfolders(of: inner.id, path: "").map(\.name) == ["Trip"])

        // Without the outer source the inner one is the only owner again.
        let revision = library.revision
        library.removeSource(outer.id)
        #expect(library.revision > revision)
        #expect(library.items(in: .everything).map(\.filename).sorted() == ["c.jpg", "clip.mov"])
        #expect(library.items(in: .everything).allSatisfy { $0.sourceID == inner.id })
        await library.waitUntilIdle()
    }

    // MARK: Source list storage

    @Test func sourceListLivesInABackupExcludedFileAndMigratesFromUserDefaults() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let storage = LibraryStorage.contained(in: context.fixture.storage)
        let file = storage.sourcesFile.path(percentEncoded: false)

        // A list as saved by a build that kept it in UserDefaults.
        let legacy = MediaSource(
            id: UUID(), name: "Old Drive",
            bookmark: try SourceAccess.makeBookmark(for: context.fixture.drive), dateAdded: .now
        )
        context.defaults.set(try JSONEncoder().encode([legacy]), forKey: "sources.v1")
        #expect(!FileManager.default.fileExists(atPath: file))

        let library = context.makeLibrary()
        await library.bootstrap()
        #expect(library.sources == [legacy])
        #expect(context.defaults.object(forKey: "sources.v1") == nil)
        #expect(FileManager.default.fileExists(atPath: file))
        let folder = storage.sourcesFile.deletingLastPathComponent()
        #expect(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        await library.waitUntilIdle()
        #expect(library.items(in: .everything).count == 4)

        // Later changes go to the file only.
        let extra = context.fixture.base.appending(path: "second", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        let added = try await library.addSource(at: extra)
        await library.waitUntilIdle()
        #expect(context.defaults.object(forKey: "sources.v1") == nil)
        #expect(SourceListStore(file: storage.sourcesFile).load()?.map(\.id) == [legacy.id, added.id])

        let relaunched = context.makeLibrary()
        await relaunched.bootstrap()
        #expect(relaunched.sources.map(\.id) == [legacy.id, added.id])
        await relaunched.waitUntilIdle()
    }

    // MARK: Availability checks

    @Test func availabilityChecksAreCoalescedAndHarmlessWhenNothingChanged() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let revision = library.revision

        // E.g. the viewer reporting a burst of failed decodes.
        for _ in 0..<500 { library.refreshAvailability() }
        await library.waitUntilIdle()

        #expect(library.status(of: source.id) == .connected)
        #expect(library.revision == revision) // no rescan, no churn
        #expect(library.items(in: .everything).count == 4)
    }

    @Test func rescanOfAVanishedSourceDisconnectsIt() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.populate()
        let library = context.makeLibrary()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()

        let parked = context.fixture.base.appending(path: "unplugged", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: context.fixture.drive, to: parked)
        library.rescan(source.id)
        await library.waitUntilIdle()
        #expect(library.status(of: source.id) == .disconnected)
        #expect(library.items(in: .everything).isEmpty)

        // Rescanning a disconnected source is how "try again" works.
        try FileManager.default.moveItem(at: parked, to: context.fixture.drive)
        library.rescan(source.id)
        await library.waitUntilIdle()
        #expect(library.status(of: source.id) == .connected)
        #expect(library.items(in: .everything).count == 4)
    }
}
