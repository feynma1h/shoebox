import CoreGraphics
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

    @Test func groupingSegmentsShareTheWidestLabelsWidth() {
        #expect(EqualWidthHStack.segmentWidth([40, 51, 15]) == 51)
        #expect(EqualWidthHStack.segmentWidth([]) == 0)
    }

    @Test func zoomLevelsGrowFromTheDefaultCell() {
        let cell = Metrics.Library.Scaled.gridCell
        #expect(GridZoom.target(level: GridZoom.defaultLevel, defaultCell: cell) == cell)
        // Each level is larger than the one before, by the same factor.
        for level in 1...GridZoom.maxLevel {
            let ratio = GridZoom.target(level: level, defaultCell: cell) / GridZoom.target(level: level - 1, defaultCell: cell)
            #expect(abs(ratio - Metrics.Library.Math.zoomStep) < 1e-9)
        }
        // Out-of-range levels clamp to the ends.
        #expect(GridZoom.target(level: -1, defaultCell: cell) == GridZoom.target(level: 0, defaultCell: cell))
        #expect(GridZoom.target(level: GridZoom.maxLevel + 1, defaultCell: cell) == GridZoom.target(level: GridZoom.maxLevel, defaultCell: cell))
    }

    @Test func zoomingInNeverAddsColumns() {
        // Phone, iPad and Mac widths, at the default text size and a much larger one.
        for width in [CGFloat(402), 834, 1440] {
            for cell in [Metrics.Library.Scaled.gridCell, Metrics.Library.Scaled.gridCell * 3] {
                let columns = (0...GridZoom.maxLevel).map { GridZoom.columns(forWidth: width, level: $0, defaultCell: cell) }
                #expect(columns == columns.sorted(by: >))
                #expect(columns.allSatisfy { $0 >= 1 })
            }
            // At the default text size every level shows a different number of columns.
            let columns = (0...GridZoom.maxLevel).map { GridZoom.columns(forWidth: width, level: $0, defaultCell: Metrics.Library.Scaled.gridCell) }
            #expect(Set(columns).count == columns.count)
        }
    }

    @Test func libraryAndFoldersKeepSeparateOrders() {
        #expect(StorageKeys.sort != StorageKeys.folderSort)
        #expect(StorageKeys.defaultLibrarySort == .oldestFirst)
        #expect(StorageKeys.defaultFolderSort == .newestFirst)
        #expect(FolderCoverRule().sort == StorageKeys.defaultFolderSort)
    }

    @Test func visibleDatesSpanWhatIsOnScreen() {
        let day: TimeInterval = 86_400
        func item(_ days: Double) -> MediaItem {
            MediaItem(sourceID: UUID(), relativePath: "\(days).jpg", kind: .photo, fileSize: 1,
                      date: Date(timeIntervalSinceReferenceDate: 800 * day + days * day), modificationDate: .now)
        }
        let items = [item(0), item(0.1), item(40)]
        let first = items[0].date, last = items[2].date
        #expect(VisibleDatesLabel.text(for: items, in: 0...2, sort: .oldestFirst)
                == (first..<last).formatted(.interval.day().month(.abbreviated).year()))
        // Newest first: the same span, earliest date first.
        #expect(VisibleDatesLabel.text(for: items.reversed(), in: 0...2, sort: .newestFirst)
                == (first..<last).formatted(.interval.day().month(.abbreviated).year()))
        // One day on screen: just that day.
        #expect(VisibleDatesLabel.text(for: items, in: 0...1, sort: .oldestFirst)
                == first.formatted(.dateTime.day().month(.abbreviated).year()))
        #expect(VisibleDatesLabel.text(for: items, in: 0...2, sort: .name) == nil)
        #expect(VisibleDatesLabel.text(for: items, in: 0...5, sort: .oldestFirst) == nil)
    }
}
