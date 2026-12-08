import Foundation
import Testing
@testable import Shoebox

/// A reading of the Recently Deleted folder (every scan starts with one) that a Delete or
/// a Recover overtakes must not write the page's list back to what it was.
@MainActor
struct RecentlyDeletedRaceTests {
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

    private func makeSource(_ context: Context) async throws -> (Library, MediaSource) {
        try context.fixture.writeImage("a.jpg", exifDate: "2022:03:01 09:00:00")
        try context.fixture.writeImage("b.jpg", exifDate: "2022:03:02 09:00:00")
        let library = context.makeLibrary()
        await library.bootstrap()
        let source = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        return (library, source)
    }

    /// Lets the reading started by `refresh` finish reading the folder (it then waits
    /// out `recentlyDeletedListingDelay` before using what it read).
    private func letTheReadingRead() async throws {
        try await Task.sleep(for: .milliseconds(80))
    }

    @Test func aDeleteDuringAReadingStaysOnThePage() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        let (library, source) = try await makeSource(context)
        let a = try #require(library.items(in: .everything).first { $0.filename == "a.jpg" })

        library.recentlyDeletedListingDelay = .milliseconds(400)
        let reading = Task { await library.refreshRecentlyDeleted(source.id) }
        try await letTheReadingRead()
        try await library.moveToRecentlyDeleted(a)
        #expect(library.recentlyDeletedItems.map(\.originalPath) == ["a.jpg"])
        await reading.value

        #expect(library.recentlyDeletedItems.map(\.originalPath) == ["a.jpg"])
    }

    @Test func aRecoverDuringAReadingDoesNotComeBack() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        let (library, source) = try await makeSource(context)
        let a = try #require(library.items(in: .everything).first { $0.filename == "a.jpg" })
        try await library.moveToRecentlyDeleted(a)
        let deleted = try #require(library.recentlyDeletedItems.first)

        library.recentlyDeletedListingDelay = .milliseconds(400)
        let reading = Task { await library.refreshRecentlyDeleted(source.id) }
        try await letTheReadingRead()
        try await library.recover(deleted)
        await reading.value

        #expect(library.recentlyDeletedItems.isEmpty)
        #expect(library.items(in: .everything).map(\.filename) == ["a.jpg", "b.jpg"])
    }

    @Test func aQuietReadingIsUsedAsIs() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        let (library, source) = try await makeSource(context)
        let a = try #require(library.items(in: .everything).first { $0.filename == "a.jpg" })
        try await library.moveToRecentlyDeleted(a)
        // Something outside Shoebox emptied the list: a reading with nothing changing
        // under it simply shows what is on the drive.
        library.recentlyDeletedBySource[source.id] = []
        await library.refreshRecentlyDeleted(source.id)
        #expect(library.recentlyDeletedItems.map(\.originalPath) == ["a.jpg"])
    }
}
