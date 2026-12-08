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

        let oldest = await GridModel.build(items: items, sort: .oldestFirst, search: "")
        #expect(names(oldest.items) == ["one.jpg", "two.jpg", "three.jpg", "four.jpg"])
        #expect(oldest.years.map(\.range) == [0..<3, 3..<4])
        #expect(oldest.months.map(\.range) == [0..<2, 2..<3, 3..<4])

        let newest = await GridModel.build(items: items, sort: .newestFirst, search: "")
        #expect(names(newest.items) == ["four.jpg", "three.jpg", "two.jpg", "one.jpg"])
        #expect(newest.years.map(\.range) == [0..<1, 1..<4])
        #expect(newest.years.map(\.title) == oldest.years.map(\.title).reversed())
        #expect(newest.months.map(\.title) == oldest.months.map(\.title).reversed())

        // Cards are cut on the date the order follows.
        let modified = await GridModel.build(items: items, sort: .recentlyModified, search: "")
        #expect(names(modified.items) == ["three.jpg", "one.jpg", "four.jpg", "two.jpg"])
        #expect(modified.years.map(\.range) == [0..<2, 2..<4])

        // A name order is not chronological: no years or months.
        let byName = await GridModel.build(items: items, sort: .name, search: "")
        #expect(names(byName.items) == ["four.jpg", "one.jpg", "three.jpg", "two.jpg"])
        #expect(byName.years.isEmpty && byName.months.isEmpty)

        let searched = await GridModel.build(items: items, sort: .newestFirst, search: "t")
        #expect(names(searched.items) == ["three.jpg", "two.jpg"])
    }

    @Test func cardsTileTheGridInEveryOrder() async {
        let items = (0..<500).map { item("f/\($0 % 7)/p\($0).jpg", taken: Double($0) * 50_000, modified: Double(($0 * 37) % 500) * 50_000) }
        for sort in MediaSort.allCases where sort.groupsByDate {
            let contents = await GridModel.build(items: items, sort: sort, search: "")
            #expect(contents.items.count == items.count)
            for cards in [contents.years, contents.months] {
                #expect(Set(cards.map(\.id)).count == cards.count, "\(sort)")
                #expect(cards.first?.range.lowerBound == 0)
                #expect(cards.last?.range.upperBound == items.count)
                for (a, b) in zip(cards, cards.dropFirst()) { #expect(a.range.upperBound == b.range.lowerBound) }
                for card in cards { #expect(card.range.contains(card.keyIndex)) }
                // Every item finds its card.
                for index in stride(from: 0, to: items.count, by: 13) {
                    let found = GridSnapshot.cardIndex(containing: index, in: cards)
                    #expect(found.map { cards[$0].range.contains(index) } == true)
                }
            }
            // Years are whole runs of months.
            let monthStarts = Set(contents.months.map(\.range.lowerBound))
            #expect(contents.years.allSatisfy { monthStarts.contains($0.range.lowerBound) })
            #expect(contents.years.count < contents.months.count)
        }
    }

    @Test func cardsPreferAPhotoAsTheKeyItem() async {
        let day: TimeInterval = 86_400
        let items = (0..<5).map { i in
            MediaItem(
                sourceID: source, relativePath: "m\(i).mov", kind: i == 4 ? .photo : .video, fileSize: 1,
                date: Date(timeIntervalSinceReferenceDate: Double(i) * day), modificationDate: .distantPast
            )
        }
        let contents = await GridModel.build(items: items, sort: .oldestFirst, search: "")
        #expect(contents.months.count == 1)
        #expect(contents.months[0].keyIndex == 4)
    }

    @Test func eachOrderAgreesWithItsPairwiseComparison() {
        let items = sample + [item("b/IMG_2.JPG", taken: 100, modified: 900), item("Café.jpg", taken: 250, modified: 250)]
        for sort in MediaSort.allCases {
            let sorted = sort.sorted(items)
            #expect(zip(sorted, sorted.dropFirst()).allSatisfy { sort.precedes($0, $1) }, "\(sort)")
        }
    }

    @Test func fastNameComparisonMatchesTheKeys() {
        let names = ["IMG_10.jpg", "img_9.JPG", "a/b/Zebra.png", "x/apple10.jpg", "apple9.JPG", "Ärger.jpg", "äpfel.jpg", "photo", "PHOTO", "0001.jpg", "1.jpg", "d/"]
        for a in names {
            for b in names {
                let slow = NaturalOrder.compare(NaturalOrder.key(forPath: a), NaturalOrder.key(forPath: b))
                #expect(NaturalOrder.compareNames(a, b).signum() == slow.signum(), "\(a) vs \(b)")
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
