import Foundation
import Testing
@testable import Shoebox

/// The grid's multi-selection, the words for it, and Duplicate / Delete of many items.
struct SelectionTests {
    private let source = UUID()

    private func items(_ count: Int, kind: MediaKind = .photo) -> [MediaItem] {
        (0..<count).map { makeItem(source, String(format: "pics/%02d.jpg", $0), kind: kind, date: TimeInterval($0)) }
    }

    private func selected(_ selection: GridSelection, in items: [MediaItem]) -> [Int] {
        items.indices.filter { selection.contains(items[$0].id) }
    }

    // MARK: Model

    @Test func toggleSelectOnlyAndClear() {
        let items = items(5)
        var selection = GridSelection()
        selection.toggle(items[1].id)
        selection.toggle(items[3].id)
        #expect(selected(selection, in: items) == [1, 3])
        selection.toggle(items[1].id)
        #expect(selected(selection, in: items) == [3])
        #expect(selection.lead == items[1].id)

        selection.selectOnly(items[4].id)
        #expect(selected(selection, in: items) == [4])
        #expect(selection.selectedItems(in: items).map(\.id) == [items[4].id])

        selection.beginSelecting()
        selection.clear()
        #expect(selection.isEmpty)
        #expect(selection.isSelecting)
        selection.toggle(items[0].id)
        selection.endSelecting()
        #expect(selection.isEmpty)
        #expect(!selection.isSelecting)
    }

    @Test func shiftExtendGrowsAndShrinksFromTheAnchor() {
        let items = items(10)
        var selection = GridSelection()
        // No anchor yet: a ⇧-click selects just that item.
        selection.extend(to: 2, in: items)
        #expect(selected(selection, in: items) == [2])

        selection.selectOnly(items[3].id)
        selection.extend(to: 6, in: items)
        #expect(selected(selection, in: items) == [3, 4, 5, 6])
        // Going back past the anchor replaces the range, as in the Finder.
        selection.extend(to: 1, in: items)
        #expect(selected(selection, in: items) == [1, 2, 3])
        #expect(selection.lead == items[1].id)

        // A ⌘-clicked item outside the range stays; the anchor moves to it.
        selection.toggle(items[8].id)
        selection.extend(to: 9, in: items)
        #expect(selected(selection, in: items) == [1, 2, 3, 8, 9])
    }

    @Test func selectAllAndPrune() {
        let all = items(6)
        var selection = GridSelection()
        selection.selectAll(all)
        #expect(selection.count == 6)
        #expect(selection.selectedItems(in: all) == all)

        // Items 1 and 4 vanish (deleted, or their drive went away).
        let remaining = all.enumerated().filter { ![1, 4].contains($0.offset) }.map(\.element)
        let dropped = selection.prune(keeping: remaining)
        #expect(dropped)
        #expect(selection.selectedItems(in: remaining) == remaining)
        let droppedAgain = selection.prune(keeping: remaining)
        #expect(!droppedAgain)

        // The anchor going away means a ⇧-click starts afresh.
        selection.selectOnly(all[2].id)
        selection.prune(keeping: all.filter { $0.id != all[2].id })
        #expect(selection.isEmpty)
        #expect(selection.anchor == nil)
        #expect(selection.lead == nil)
    }

    @Test func dragSelectsAndDeselectsARange() {
        let items = items(12)
        var selection = GridSelection()
        selection.beginSelecting()
        selection.toggle(items[0].id)

        // Starting on an unselected cell selects what the drag passes over.
        selection.beginDrag(at: 3, in: items)
        selection.updateDrag(to: 7, in: items)
        #expect(selected(selection, in: items) == [0, 3, 4, 5, 6, 7])
        // Moving back gives the cells left behind their old state.
        selection.updateDrag(to: 5, in: items)
        #expect(selected(selection, in: items) == [0, 3, 4, 5])
        // Past the start, the other way.
        selection.updateDrag(to: 1, in: items)
        #expect(selected(selection, in: items) == [0, 1, 2, 3])
        selection.endDrag()
        #expect(!selection.isDragging)

        // Starting on a selected cell deselects.
        selection.beginDrag(at: 2, in: items)
        selection.updateDrag(to: 0, in: items)
        #expect(selected(selection, in: items) == [3])
        selection.endDrag()
    }

    // MARK: Words

    @Test func selectionTitlesAndDeleteWording() {
        let photos = items(3)
        let videos = items(2, kind: .video)
        #expect(BulkActionText.selectionTitle([]) == "Select Items")
        #expect(BulkActionText.selectionTitle(Array(photos.prefix(1))) == "1 Photo Selected")
        #expect(BulkActionText.selectionTitle(photos) == "3 Photos Selected")
        #expect(BulkActionText.selectionTitle(videos) == "2 Videos Selected")
        #expect(BulkActionText.selectionTitle(photos + videos) == "5 Items Selected")

        #expect(BulkActionText.deleteButton(photos) == "Delete 3 Photos")
        #expect(BulkActionText.deleteButton(photos + videos) == "Delete 5 Items")
        #expect(BulkActionText.deleteButton(Array(videos.prefix(1))) == "Delete Video")
        #expect(BulkActionText.deleteMessage(photos, drives: ["Card"])
            == "These 3 photos will be moved to Recently Deleted on “Card”. They will be deleted permanently after 30 days.")
        #expect(BulkActionText.deleteMessage(photos + videos, drives: ["Card", "SSD"])
            == "These 5 items will be moved to Recently Deleted on “Card” and “SSD”. They will be deleted permanently after 30 days.")
        #expect(BulkActionText.failureTitle(action: .delete, failed: 2, of: 12) == "Couldn’t Delete 2 of 12 Items")
    }

    // MARK: Actions on many items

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

    @Test func deleteManyMovesAllToRecentlyDeletedInOneUpdate() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        for index in 0..<6 {
            try context.fixture.writeImage("pics/\(index).jpg", exifDate: "2020:01:01 09:00:0\(index)")
        }
        let library = context.makeLibrary()
        await library.bootstrap()
        _ = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let all = library.items(in: .everything)
        #expect(all.count == 6)

        let victims = [all[0], all[2], all[3], all[5]]
        let revision = library.revision
        let outcome = await library.moveToRecentlyDeleted(victims)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.succeeded.map(\.id) == victims.map(\.id))
        #expect(library.revision == revision + 1)
        #expect(library.items(in: .everything).map(\.filename) == ["1.jpg", "4.jpg"])
        #expect(Set(library.recentlyDeletedItems.map(\.originalPath)) == Set(victims.map(\.relativePath)))
        for victim in victims {
            #expect(!FileManager.default.fileExists(atPath: context.fixture.url(victim.relativePath).path(percentEncoded: false)))
        }

        // An item already gone is reported; the rest still go.
        let outcome2 = await library.moveToRecentlyDeleted([all[0], all[1]])
        #expect(outcome2.succeeded.map(\.id) == [all[1].id])
        #expect(outcome2.failures.map(\.item.id) == [all[0].id])
        #expect(library.items(in: .everything).map(\.filename) == ["4.jpg"])
    }

    @Test func duplicateManyCopiesEachInOrder() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        try context.fixture.writeImage("a/x.jpg", exifDate: "2020:01:01 09:00:00")
        try context.fixture.writeImage("b/y.jpg", exifDate: "2020:01:02 09:00:00")
        try context.fixture.writeImage("z.jpg", exifDate: "2020:01:03 09:00:00")
        let library = context.makeLibrary()
        await library.bootstrap()
        _ = try await library.addSource(at: context.fixture.drive)
        await library.waitUntilIdle()
        let all = library.items(in: .everything)

        let revision = library.revision
        let outcome = await library.duplicate(all)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.succeeded.map(\.relativePath) == ["a/x copy.jpg", "b/y copy.jpg", "z copy.jpg"])
        #expect(library.revision == revision + 1)
        #expect(library.items(in: .everything).map(\.filename) == ["x copy.jpg", "x.jpg", "y copy.jpg", "y.jpg", "z copy.jpg", "z.jpg"])
        for copy in outcome.succeeded {
            #expect(FileManager.default.fileExists(atPath: context.fixture.url(copy.relativePath).path(percentEncoded: false)))
        }
    }

    @Test func manyItemsOnADisconnectedDriveFail() async throws {
        let context = try Context()
        defer { context.cleanUp() }
        let library = context.makeLibrary()
        await library.bootstrap()
        let ghost = items(3)
        let outcome = await library.moveToRecentlyDeleted(ghost)
        #expect(outcome.succeeded.isEmpty)
        #expect(outcome.failures.count == 3)
        #expect(outcome.failures.allSatisfy { ($0.error as? MediaActionError) == .unavailable })
        #expect(!library.canChange(ghost))
        #expect(!library.canChange([]))
    }
}
