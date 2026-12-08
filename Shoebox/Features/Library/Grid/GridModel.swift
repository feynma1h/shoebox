import Foundation
import Observation

/// One date group of the grid: a contiguous range into the snapshot's items.
nonisolated struct GridSection: Identifiable, Sendable, Equatable {
    let id: String
    /// Empty for the ungrouped "All" grid (no header).
    let title: String
    let range: Range<Int>
}

/// Everything that determines the grid's contents apart from the library revision.
nonisolated struct GridQuery: Hashable, Sendable {
    var scope: LibraryScope
    var filter: MediaFilter
    var sort: MediaSort = .oldestFirst
    var grouping: GridGrouping
    var search: String
}

/// Immutable result of one derivation; the grid renders straight from it.
nonisolated struct GridSnapshot: Sendable {
    var query: GridQuery?
    var items: [MediaItem] = []
    var sections: [GridSection] = []
    /// Changes whenever the query (not just the library revision) changes, so
    /// the grid can start from its default scroll position again.
    var resetToken = 0

    /// Index of the section containing item `index` (binary search).
    func sectionIndex(containing index: Int) -> Int? {
        var low = 0
        var high = sections.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = sections[mid].range
            if index < range.lowerBound {
                high = mid - 1
            } else if index >= range.upperBound {
                low = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }
}

/// Derives the grid's sections once per (library revision, query) — never in a
/// view body — doing the filtering and grouping off the main actor.
@Observable
final class GridModel {
    private(set) var snapshot = GridSnapshot()
    private(set) var isLoaded = false

    func reload(from library: Library, query: GridQuery) async {
        // New items while a cell's menu is open would shift the cells under it.
        guard await CellMenuPresence.waitUntilClosed() else { return }
        let base = library.items(in: query.scope, filter: query.filter)
        let (items, sections) = await Self.build(
            items: base, sort: query.sort, grouping: query.grouping, search: query.search
        )
        guard !Task.isCancelled else { return }
        let token = snapshot.query == query ? snapshot.resetToken : snapshot.resetToken + 1
        snapshot = GridSnapshot(query: query, items: items, sections: sections, resetToken: token)
        isLoaded = true
    }

    @concurrent
    nonisolated static func build(
        items: [MediaItem],
        sort: MediaSort = .oldestFirst,
        grouping: GridGrouping,
        search: String
    ) async -> ([MediaItem], [GridSection]) {
        var items = items
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            // relativePath covers both the filename and every enclosing folder name.
            items = items.filter {
                $0.relativePath.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        guard !items.isEmpty else { return ([], []) }

        // The library hands items back oldest-first, which makes the default
        // order free; the others are derived here, off the main actor. The
        // sections below rely on the items being in the chosen order.
        items = sort.sorted(items)
        if Task.isCancelled { return ([], []) }

        // Date sections only mean something in a chronological order.
        guard sort.groupsByDate, let component = grouping.calendarComponent else {
            return (items, [GridSection(id: "all", title: "", range: 0..<items.count)])
        }

        let calendar = Calendar.current
        var sections: [GridSection] = []
        var sectionStart = 0
        var interval = calendar.dateInterval(of: component, for: sort.sectionDate(of: items[0]))

        func close(at end: Int) {
            let date = interval?.start ?? sort.sectionDate(of: items[sectionStart])
            sections.append(GridSection(
                id: "\(grouping.rawValue)-\(Int(date.timeIntervalSinceReferenceDate))",
                title: title(for: date, grouping: grouping),
                range: sectionStart..<end
            ))
        }

        for index in 1..<items.count {
            if index % 4096 == 0, Task.isCancelled { return ([], []) }
            let date = sort.sectionDate(of: items[index])
            if let interval, date >= interval.start, date < interval.end { continue }
            close(at: index)
            sectionStart = index
            interval = calendar.dateInterval(of: component, for: date)
        }
        close(at: items.count)
        return (items, sections)
    }

    private nonisolated static func title(for date: Date, grouping: GridGrouping) -> String {
        switch grouping {
        case .years: date.formatted(.dateTime.year())
        case .months: date.formatted(.dateTime.month(.wide).year())
        case .days: date.formatted(.dateTime.weekday(.abbreviated).day().month(.wide).year())
        case .all: ""
        }
    }
}
