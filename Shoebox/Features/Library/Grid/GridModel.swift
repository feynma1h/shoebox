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
        let base = library.items(in: query.scope, filter: query.filter)
        let (items, sections) = await Self.build(items: base, grouping: query.grouping, search: query.search)
        guard !Task.isCancelled else { return }
        let token = snapshot.query == query ? snapshot.resetToken : snapshot.resetToken + 1
        snapshot = GridSnapshot(query: query, items: items, sections: sections, resetToken: token)
        isLoaded = true
    }

    @concurrent
    nonisolated static func build(
        items: [MediaItem],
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

        // The library hands items back oldest-first; be defensive, since the
        // sections below rely on it.
        var isSorted = true
        for index in 1..<items.count where items[index].date < items[index - 1].date {
            isSorted = false
            break
        }
        if !isSorted { items.sort { $0.date < $1.date } }

        guard let component = grouping.calendarComponent else {
            return (items, [GridSection(id: "all", title: "", range: 0..<items.count)])
        }

        let calendar = Calendar.current
        var sections: [GridSection] = []
        var sectionStart = 0
        var interval = calendar.dateInterval(of: component, for: items[0].date)

        func close(at end: Int) {
            let date = interval?.start ?? items[sectionStart].date
            sections.append(GridSection(
                id: "\(grouping.rawValue)-\(Int(date.timeIntervalSinceReferenceDate))",
                title: title(for: date, grouping: grouping),
                range: sectionStart..<end
            ))
        }

        for index in 1..<items.count {
            if index % 4096 == 0, Task.isCancelled { return ([], []) }
            let date = items[index].date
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
