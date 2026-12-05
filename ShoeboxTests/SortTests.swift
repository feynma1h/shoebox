import Foundation
import Testing
@testable import Shoebox

struct SortTests {
    private let source = UUID()

    private func item(_ path: String, taken: TimeInterval, modified: TimeInterval? = nil) -> MediaItem {
        MediaItem(
            sourceID: source, relativePath: path, kind: .photo, fileSize: 10,
            date: Date(timeIntervalSinceReferenceDate: taken),
            modificationDate: Date(timeIntervalSinceReferenceDate: modified ?? taken)
        )
    }

    private var sample: [MediaItem] {
        [
            item("b/IMG_10.jpg", taken: 100, modified: 900),
            item("a/img_9.JPG", taken: 200, modified: 500),
            item("c/Beach.mov", taken: 300, modified: 700),
            item("apple.png", taken: 400, modified: 600),
        ]
    }

    private func names(_ items: [MediaItem]) -> [String] { items.map(\.filename) }

    @Test func oldestFirstKeepsLibraryOrderAndRepairsDisorder() {
        #expect(MediaSort.oldestFirst.sorted(sample) == sample)
        #expect(MediaSort.oldestFirst.sorted(sample.reversed()) == sample)
    }

    @Test func newestFirstIsTheExactReverse() {
        #expect(MediaSort.newestFirst.sorted(sample) == sample.reversed())
    }

    @Test func recentlyModifiedPutsLatestChangeFirst() {
        #expect(names(MediaSort.recentlyModified.sorted(sample)) == ["IMG_10.jpg", "Beach.mov", "apple.png", "img_9.JPG"])
    }

    @Test func nameIgnoresFoldersAndCaseAndCountsNumbers() {
        #expect(names(MediaSort.name.sorted(sample)) == ["apple.png", "Beach.mov", "img_9.JPG", "IMG_10.jpg"])
    }

    @Test func equalKeysFallBackToAStableOrder() {
        let twins = [item("z/same.jpg", taken: 5), item("a/same.jpg", taken: 5), item("m/same.jpg", taken: 5)]
        for sort in MediaSort.allCases {
            let once = sort.sorted(twins)
            #expect(sort.sorted(twins.reversed()) == once, "\(sort)")
            #expect(Set(once) == Set(twins))
        }
        #expect(MediaSort.name.sorted(twins).map(\.relativePath) == ["a/same.jpg", "m/same.jpg", "z/same.jpg"])
    }

    @Test func naturalOrderComparesDigitRunsAsNumbers() {
        func before(_ a: String, _ b: String) -> Bool {
            NaturalOrder.compare(NaturalOrder.key(forPath: a), NaturalOrder.key(forPath: b)) < 0
        }
        #expect(before("IMG_2.jpg", "IMG_10.jpg"))
        #expect(before("IMG_0099.jpg", "IMG_100.jpg"))
        #expect(before("a.jpg", "B.jpg"))
        #expect(before("photo", "photo1"))
        #expect(before("x/zebra.jpg", "y/apple10.jpg") == false)
        #expect(before("12345678901234567890123.jpg", "12345678901234567890124.jpg"))
        #expect(NaturalOrder.compare(NaturalOrder.key(forPath: "A/Same.JPG"), NaturalOrder.key(forPath: "b/same.jpg")) == 0)
    }

    @Test func gridFollowsTheSortAndSectionsStayContiguous() async {
        let day: TimeInterval = 86_400
        let items = [
            item("one.jpg", taken: 0, modified: 400 * day),
            item("two.jpg", taken: 1 * day, modified: 2 * day),
            item("three.jpg", taken: 40 * day, modified: 401 * day),
            item("four.jpg", taken: 400 * day, modified: 3 * day),
        ]

        let oldest = await GridModel.build(items: items, sort: .oldestFirst, grouping: .years, search: "")
        #expect(names(oldest.0) == ["one.jpg", "two.jpg", "three.jpg", "four.jpg"])
        #expect(oldest.1.map(\.range) == [0..<3, 3..<4])

        let newest = await GridModel.build(items: items, sort: .newestFirst, grouping: .years, search: "")
        #expect(names(newest.0) == ["four.jpg", "three.jpg", "two.jpg", "one.jpg"])
        #expect(newest.1.map(\.range) == [0..<1, 1..<4])
        #expect(newest.1.map(\.title) == oldest.1.map(\.title).reversed())

        // Sections are cut on the date the order follows.
        let modified = await GridModel.build(items: items, sort: .recentlyModified, grouping: .years, search: "")
        #expect(names(modified.0) == ["three.jpg", "one.jpg", "four.jpg", "two.jpg"])
        #expect(modified.1.map(\.range) == [0..<2, 2..<4])

        // A name order is not chronological: one untitled section whatever the grouping.
        let byName = await GridModel.build(items: items, sort: .name, grouping: .days, search: "")
        #expect(names(byName.0) == ["four.jpg", "one.jpg", "three.jpg", "two.jpg"])
        #expect(byName.1.map(\.range) == [0..<4])
        #expect(byName.1.first?.title == "")

        let searched = await GridModel.build(items: items, sort: .newestFirst, grouping: .all, search: "t")
        #expect(names(searched.0) == ["three.jpg", "two.jpg"])
    }

    @Test func sectionIDsAreUniqueInEveryOrder() async {
        let items = (0..<500).map { item("f/\($0 % 7)/p\($0).jpg", taken: Double($0) * 50_000, modified: Double(($0 * 37) % 500) * 50_000) }
        for sort in MediaSort.allCases {
            for grouping in GridGrouping.allCases {
                let (sorted, sections) = await GridModel.build(items: items, sort: sort, grouping: grouping, search: "")
                #expect(sorted.count == items.count)
                #expect(Set(sections.map(\.id)).count == sections.count, "\(sort) \(grouping)")
                #expect(sections.map(\.range.count).reduce(0, +) == items.count)
                #expect(sections.first?.range.lowerBound == 0)
                for (a, b) in zip(sections, sections.dropFirst()) { #expect(a.range.upperBound == b.range.lowerBound) }
            }
        }
    }

    @Test func largeLibrarySortsQuickly() {
        let items = (0..<100_000).map {
            item("dir\($0 % 300)/IMG_\(($0 * 7919) % 100_000).jpg", taken: Double($0), modified: Double(($0 * 104_729) % 100_000))
        }
        let clock = ContinuousClock()
        for sort in MediaSort.allCases {
            var result: [MediaItem] = []
            let elapsed = clock.measure { result = sort.sorted(items) }
            #expect(result.count == items.count)
            // Generous: this guards against an accidental quadratic or per-comparison string work.
            #expect(elapsed < .seconds(5), "\(sort) took \(elapsed)")
        }
    }

    @Test func sortRawValuesAreStableForPersistence() {
        #expect(MediaSort.allCases.map(\.rawValue) == ["oldestFirst", "newestFirst", "recentlyModified", "name"])
    }
}
