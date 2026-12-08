import Foundation
import Testing
@testable import Shoebox

struct BrowserSettingsTests {
    private func defaults() -> UserDefaults {
        let name = "BrowserSettingsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func daysBecomesAll() {
        let store = defaults()
        store.set("days", forKey: StorageKeys.grouping)
        StorageKeys.migrate(store)
        #expect(store.string(forKey: StorageKeys.grouping) == "all")
    }

    @Test func otherGroupingsStay() {
        for value in ["years", "months", "all"] {
            let store = defaults()
            store.set(value, forKey: StorageKeys.grouping)
            StorageKeys.migrate(store)
            #expect(store.string(forKey: StorageKeys.grouping) == value)
        }
        let empty = defaults()
        StorageKeys.migrate(empty)
        #expect(empty.object(forKey: StorageKeys.grouping) == nil)
    }

    @Test func thePillHasYearsMonthsAll() {
        #expect(GridGrouping.allCases.map(\.rawValue) == ["years", "months", "all"])
        #expect(GridGrouping.years.finer == .months)
        #expect(GridGrouping.months.finer == .all)
    }

    @Test func libraryAndFoldersKeepSeparateOrders() {
        #expect(StorageKeys.sort != StorageKeys.folderSort)
        #expect(StorageKeys.defaultLibrarySort == .oldestFirst)
        #expect(StorageKeys.defaultFolderSort == .newestFirst)
        #expect(FolderCoverRule().sort == StorageKeys.defaultFolderSort)
    }

    @Test func scrollDateFollowsTheView() {
        let day: TimeInterval = 86_400
        let items = [MediaItem(sourceID: UUID(), relativePath: "a.jpg", kind: .photo, fileSize: 1,
                               date: Date(timeIntervalSinceReferenceDate: 800 * day), modificationDate: .now)]
        let date = items[0].date
        #expect(ScrollDateLabel.text(for: items, at: 0, sort: .oldestFirst, grouping: .years, zoomLevel: 2) == date.formatted(.dateTime.year()))
        #expect(ScrollDateLabel.text(for: items, at: 0, sort: .oldestFirst, grouping: .months, zoomLevel: 2) == date.formatted(.dateTime.month(.wide).year()))
        #expect(ScrollDateLabel.text(for: items, at: 0, sort: .oldestFirst, grouping: .all, zoomLevel: 0) == date.formatted(.dateTime.month(.wide).year()))
        #expect(ScrollDateLabel.text(for: items, at: 0, sort: .oldestFirst, grouping: .all, zoomLevel: 3) == date.formatted(.dateTime.day().month(.abbreviated).year()))
        #expect(ScrollDateLabel.text(for: items, at: 0, sort: .name, grouping: .all, zoomLevel: 3) == nil)
        #expect(ScrollDateLabel.text(for: items, at: 5, sort: .oldestFirst, grouping: .all, zoomLevel: 3) == nil)
    }
}
