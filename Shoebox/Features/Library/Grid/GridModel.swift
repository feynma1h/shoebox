import Foundation
import Observation

/// One section of the grid: a contiguous range into the snapshot's items. The All grid
/// has a single one with no title.
nonisolated struct GridSection: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let range: Range<Int>
}

/// A year or a month of the grid's items, shown as a card in the Years and Months views.
nonisolated struct DateCard: Identifiable, Sendable, Equatable {
    /// Start of the year or month.
    let date: Date
    /// "2024", or "Jun 2024".
    let title: String
    /// The items it stands for: a contiguous range into the snapshot's items.
    let range: Range<Int>
    /// Index of the item shown on the card.
    let keyIndex: Int

    var id: Date { date }
}

/// Everything that determines the grid's contents apart from the library revision.
nonisolated struct GridQuery: Hashable, Sendable {
    var scope: LibraryScope
    var filter: MediaFilter
    var sort: MediaSort = .oldestFirst
    var search: String
}

/// What one derivation produces: the items in grid order and their years and months.
nonisolated struct GridContents: Sendable {
    var items: [MediaItem] = []
    /// Empty unless the order is chronological (see `MediaSort.groupsByDate`).
    var years: [DateCard] = []
    var months: [DateCard] = []
}

/// Immutable result of one derivation; the grid renders straight from it.
nonisolated struct GridSnapshot: Sendable {
    var query: GridQuery?
    var items: [MediaItem] = []
    var sections: [GridSection] = []
    var years: [DateCard] = []
    var months: [DateCard] = []
    /// Changes whenever the query (not just the library revision) changes, so
    /// the grid can start from its default scroll position again.
    var resetToken = 0

    init() {}

    init(query: GridQuery, contents: GridContents, resetToken: Int) {
        self.query = query
        items = contents.items
        sections = items.isEmpty ? [] : [GridSection(id: "all", title: "", range: 0..<items.count)]
        years = contents.years
        months = contents.months
        self.resetToken = resetToken
    }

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

    func cards(for grouping: GridGrouping) -> [DateCard] {
        switch grouping {
        case .years: years
        case .months: months
        case .all: []
        }
    }

    /// Position in `cards` of the card holding item `index` (binary search).
    static func cardIndex(containing index: Int, in cards: [DateCard]) -> Int? {
        var low = 0
        var high = cards.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = cards[mid].range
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

/// Derives the grid's contents once per (library revision, query) — never in a
/// view body — doing the filtering, sorting and grouping off the main actor.
@Observable
final class GridModel {
    private(set) var snapshot = GridSnapshot()
    private(set) var isLoaded = false

    func reload(from library: Library, query: GridQuery) async {
        // New items while a cell's menu is open would shift the cells under it.
        guard await CellMenuPresence.waitUntilClosed() else { return }
        let base = library.items(in: query.scope, filter: query.filter)
        let contents = await Self.build(items: base, sort: query.sort, search: query.search)
        guard !Task.isCancelled else { return }
        let token = snapshot.query == query ? snapshot.resetToken : snapshot.resetToken + 1
        snapshot = GridSnapshot(query: query, contents: contents, resetToken: token)
        isLoaded = true
    }

    @concurrent
    nonisolated static func build(items: [MediaItem], sort: MediaSort = .oldestFirst, search: String) async -> GridContents {
        var items = items
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            // relativePath covers both the filename and every enclosing folder name.
            items = items.filter {
                $0.relativePath.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }
        }
        guard !items.isEmpty else { return GridContents() }

        // The library hands items back oldest-first, which makes the default
        // order free; the others are derived here, off the main actor. The
        // cards below rely on the items being in the chosen order.
        items = sort.sorted(items)
        if Task.isCancelled { return GridContents() }

        // Years and months only mean something in a chronological order.
        guard sort.groupsByDate else { return GridContents(items: items) }
        guard let months = cards(of: items, sort: sort, component: .month), !Task.isCancelled else { return GridContents() }
        // A year is a run of whole months, so the months give the years' ranges cheaply.
        var years: [DateCard] = []
        let calendar = Calendar.current
        var start = 0
        for index in months.indices {
            let next = index + 1
            if next < months.count, calendar.isDate(months[next].date, equalTo: months[start].date, toGranularity: .year) { continue }
            let range = months[start].range.lowerBound..<months[index].range.upperBound
            let date = calendar.dateInterval(of: .year, for: months[start].date)?.start ?? months[start].date
            years.append(DateCard(
                date: date,
                title: date.formatted(.dateTime.year()),
                range: range,
                keyIndex: keyIndex(in: range, of: items)
            ))
            start = next
        }
        return GridContents(items: items, years: years, months: months)
    }

    /// Cuts `items` (in `sort` order) into runs of the same calendar month.
    private nonisolated static func cards(of items: [MediaItem], sort: MediaSort, component: Calendar.Component) -> [DateCard]? {
        let calendar = Calendar.current
        var cards: [DateCard] = []
        var start = 0
        var interval = calendar.dateInterval(of: component, for: sort.sectionDate(of: items[0]))

        func close(at end: Int) {
            let date = interval?.start ?? sort.sectionDate(of: items[start])
            cards.append(DateCard(
                date: date,
                title: date.formatted(.dateTime.month(.abbreviated).year()),
                range: start..<end,
                keyIndex: keyIndex(in: start..<end, of: items)
            ))
        }

        for index in 1..<max(1, items.count) {
            if index % 4096 == 0, Task.isCancelled { return nil }
            let date = sort.sectionDate(of: items[index])
            if let interval, date >= interval.start, date < interval.end { continue }
            close(at: index)
            start = index
            interval = calendar.dateInterval(of: component, for: date)
        }
        close(at: items.count)
        return cards
    }

    /// The item a card shows: a photo from the middle of its range (a video's poster
    /// frame is often dark), or the middle item when there is none close by.
    private nonisolated static func keyIndex(in range: Range<Int>, of items: [MediaItem]) -> Int {
        let middle = range.lowerBound + range.count / 2
        for step in 0..<min(range.count, 24) {
            let offset = (step + 1) / 2 * (step % 2 == 0 ? 1 : -1)
            let index = middle + offset
            if range.contains(index), items[index].kind == .photo { return index }
        }
        return middle
    }
}
