import Foundation
import Testing
@testable import Shoebox

/// A drive and a folder on it, both added as sources: changes Shoebox makes through
/// one must show in the other without a rescan.
struct NestedSourceTests {
    // MARK: Path translation

    @Test func offsetsBetweenOverlappingFolders() {
        #expect(SourcePaths.offset(from: "/Volumes/SD", to: "/Volumes/SD") == .same)
        #expect(SourcePaths.offset(from: "/Volumes/SD", to: "/Volumes/SD/DCIM/Trip") == .strip("DCIM/Trip"))
        #expect(SourcePaths.offset(from: "/Volumes/SD/DCIM/Trip", to: "/Volumes/SD") == .prepend("DCIM/Trip"))
        #expect(SourcePaths.offset(from: "/Volumes/SD/DCIM", to: "/Volumes/SD/Other") == nil)
        // A name that merely starts the same is not inside.
        #expect(SourcePaths.offset(from: "/Volumes/SD", to: "/Volumes/SD Card") == nil)
    }

    @Test func translatingPaths() {
        #expect(SourcePaths.translate("a.jpg", by: .same) == "a.jpg")
        #expect(SourcePaths.translate("DCIM/Trip/a.jpg", by: .strip("DCIM/Trip")) == "a.jpg")
        #expect(SourcePaths.translate("DCIM/Trip/day 1/a.jpg", by: .strip("DCIM/Trip")) == "day 1/a.jpg")
        #expect(SourcePaths.translate("DCIM/Other/a.jpg", by: .strip("DCIM/Trip")) == nil)
        #expect(SourcePaths.translate("DCIM/Tripod/a.jpg", by: .strip("DCIM/Trip")) == nil)
        #expect(SourcePaths.translate("a.jpg", by: .prepend("DCIM/Trip")) == "DCIM/Trip/a.jpg")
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

    @MainActor
    @Test func changesThroughOneSourceReachTheOverlappingOne() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.fixture.writeImage("DCIM/Trip/a.jpg", exifDate: "2021:07:01 10:00:00")
        try context.fixture.writeImage("DCIM/Trip/b.jpg", exifDate: "2021:07:02 10:00:00")
        try context.fixture.writeImage("DCIM/Home/c.jpg", exifDate: "2021:08:01 10:00:00")
        let library = context.makeLibrary()
        await library.bootstrap()
        // The inner folder first: a folder inside a source already added is not added again.
        let inner = try await library.addSource(at: context.fixture.url("DCIM/Trip"))
        let outer = try await library.addSource(at: context.fixture.drive)
        #expect(inner.id != outer.id)
        await library.waitUntilIdle()
        #expect(library.items(in: .source(inner.id)).map(\.filename) == ["a.jpg", "b.jpg"])
        #expect(library.items(in: .source(outer.id)).map(\.filename) == ["a.jpg", "b.jpg", "c.jpg"])

        // Delete through the drive: gone from the folder's own page too.
        let outerA = try #require(library.items(in: .source(outer.id)).first { $0.filename == "a.jpg" })
        try await library.moveToRecentlyDeleted(outerA)
        #expect(library.items(in: .source(inner.id)).map(\.filename) == ["b.jpg"])
        #expect(library.items(in: .source(outer.id)).map(\.filename) == ["b.jpg", "c.jpg"])

        // Recover: back in both.
        let deleted = try #require(library.recentlyDeletedItems.first)
        try await library.recover(deleted)
        #expect(library.items(in: .source(inner.id)).map(\.filename) == ["a.jpg", "b.jpg"])
        #expect(library.items(in: .source(outer.id)).map(\.relativePath).contains("DCIM/Trip/a.jpg"))

        // Duplicate through the folder: the copy shows on the drive's page, at its path there.
        let innerB = try #require(library.items(in: .source(inner.id)).first { $0.filename == "b.jpg" })
        let copy = try await library.duplicate(innerB)
        #expect(copy.relativePath == "b copy.jpg")
        #expect(library.items(in: .source(outer.id)).map(\.relativePath).contains("DCIM/Trip/b copy.jpg"))

        // A file outside the folder only changes the drive.
        let outerC = try #require(library.items(in: .source(outer.id)).first { $0.filename == "c.jpg" })
        try await library.moveToRecentlyDeleted(outerC)
        #expect(library.items(in: .source(inner.id)).map(\.filename) == ["a.jpg", "b copy.jpg", "b.jpg"])
        #expect(!library.items(in: .source(outer.id)).contains { $0.filename == "c.jpg" })

        // A rescan of either agrees with what the changes left.
        library.rescan(inner.id)
        library.rescan(outer.id)
        await library.waitUntilIdle()
        #expect(library.items(in: .source(inner.id)).map(\.filename) == ["a.jpg", "b copy.jpg", "b.jpg"])
        #expect(library.items(in: .source(outer.id)).map(\.filename).sorted() == ["a.jpg", "b copy.jpg", "b.jpg"])
    }
}
