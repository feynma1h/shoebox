import Foundation
import Testing
@testable import Shoebox

/// A folder's cover is the item its page shows first, in the folders' order.
struct FolderCoverTests {
    private let id = UUID()

    private func item(_ path: String, taken: TimeInterval, modified: TimeInterval, kind: MediaKind = .photo) -> MediaItem {
        MediaItem(
            sourceID: id, relativePath: path, kind: kind, fileSize: 1,
            date: Date(timeIntervalSinceReferenceDate: taken),
            modificationDate: Date(timeIntervalSinceReferenceDate: modified)
        )
    }

    private func index(_ items: [MediaItem]) -> MediaIndex {
        let index = MediaIndex()
        index.setVisible(true, for: id)
        index.apply(upserts: items.map { IndexEntry(item: $0, isRefined: true) }, for: id)
        return index
    }

    /// What a folder's page shows first: its items in `rule.sort`, with or without its subfolders'.
    private func firstOnPage(_ index: MediaIndex, _ path: String, _ rule: FolderCoverRule) -> MediaItem? {
        func first(recursive: Bool) -> MediaItem? {
            rule.sort.sorted(index.items(in: .folder(sourceID: id, path: path, recursive: recursive))).first
        }
        return rule.includesSubfolders ? first(recursive: true) : (first(recursive: false) ?? first(recursive: true))
    }

    private func expectCoversMatchPages(_ index: MediaIndex, _ label: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for sort in MediaSort.allCases {
            for nested in [true, false] {
                let rule = FolderCoverRule(sort: sort, includesSubfolders: nested)
                var parents = [""]
                while let parent = parents.popLast() {
                    for node in index.subfolders(of: id, path: parent, covers: rule) {
                        #expect(node.cover == firstOnPage(index, node.path, rule), "\(label): \(node.path) \(sort) nested=\(nested)", sourceLocation: sourceLocation)
                        parents.append(node.path)
                    }
                }
            }
        }
    }

    private var trip: [MediaItem] {
        [
            item("Trip/IMG_10.jpg", taken: 300, modified: 50),
            item("Trip/img_9.JPG", taken: 100, modified: 900),
            item("Trip/Day 2/beach.mov", taken: 500, modified: 10, kind: .video),
            item("Trip/Day 2/Apple.jpg", taken: 50, modified: 20),
            // No capture date: the file date stands in, and it follows the same rule.
            item("Trip/Day 2/scan.png", taken: 700, modified: 700),
        ]
    }

    @Test func coverIsTheFirstItemOfTheFolderInEachOrder() {
        let index = index(trip)
        func cover(_ sort: MediaSort, nested: Bool = true) -> String? {
            index.subfolders(of: id, path: "", covers: FolderCoverRule(sort: sort, includesSubfolders: nested)).first?.cover?.filename
        }
        #expect(cover(.newestFirst) == "scan.png")
        #expect(cover(.oldestFirst) == "Apple.jpg")
        #expect(cover(.recentlyModified) == "img_9.JPG")
        #expect(cover(.name) == "Apple.jpg")
        // Without subfolders the page shows only the folder's own files.
        #expect(cover(.newestFirst, nested: false) == "IMG_10.jpg")
        #expect(cover(.oldestFirst, nested: false) == "img_9.JPG")
        #expect(cover(.name, nested: false) == "img_9.JPG")
        // The default is the folders' default order, Newest First, with subfolders.
        #expect(index.subfolders(of: id, path: "").first?.cover?.filename == "scan.png")
        expectCoversMatchPages(index, "built")
    }

    @Test func folderWithOnlySubfoldersFallsBackToEverythingBelow() {
        let index = index([item("A/B/x.jpg", taken: 1, modified: 1), item("A/B/y.jpg", taken: 2, modified: 2)])
        let rule = FolderCoverRule(sort: .oldestFirst, includesSubfolders: false)
        #expect(index.subfolders(of: id, path: "", covers: rule).first?.cover?.filename == "x.jpg")
    }

    @Test func coversFollowIncrementalScanUpdates() {
        let index = index(trip)
        expectCoversMatchPages(index, "start")
        // Queried before each batch, so later batches patch the tree rather than rebuild it.
        func apply(_ items: [MediaItem], removing: [String] = [], _ label: String) {
            #expect(index.apply(upserts: items.map { IndexEntry(item: $0, isRefined: true) }, removedPaths: removing, for: id))
            expectCoversMatchPages(index, label)
        }
        apply([item("Trip/Day 2/new.jpg", taken: 900, modified: 5)], "a newer file arrives")
        apply([item("Trip/Day 2/aaa.jpg", taken: 1, modified: 999)], "an older, more recently changed file arrives")
        // The capture date is read later and moves the file in time (the cover can be unseated).
        apply([item("Trip/Day 2/new.jpg", taken: 2, modified: 5)], "the newest moves far back")
        apply([item("Trip/Day 2/aaa.jpg", taken: 2_000, modified: 999)], "the oldest moves far ahead")
        // Same date, new modification date: only Recently Modified changes.
        apply([item("Trip/img_9.JPG", taken: 100, modified: 1)], "modification date drops")
        apply([item("Trip/IMG_10.jpg", taken: 300, modified: 5_000)], "modification date rises")
        apply([], removing: ["Trip/Day 2/aaa.jpg"], "a cover is deleted")
        apply([item("Other/IMG_1.jpg", taken: 3, modified: 3)], "a new folder")
    }

    @Test func randomBatchesKeepEveryCoverRight() {
        var generator = SplitMix(seed: 7)
        var items: [String: MediaItem] = [:]
        let folders = ["a", "a/b", "a/b/c", "d", "d/e", "f"]
        func random(_ path: String) -> MediaItem {
            item(path, taken: Double(generator.next() % 10_000), modified: Double(generator.next() % 10_000),
                 kind: generator.next() % 5 == 0 ? .video : .photo)
        }
        for k in 0..<60 { let path = "\(folders[k % folders.count])/IMG_\(k).jpg"; items[path] = random(path) }
        let index = index(Array(items.values))
        expectCoversMatchPages(index, "built")
        for batch in 0..<25 {
            var upserts: [MediaItem] = []
            for _ in 0..<6 {
                let k = Int(generator.next() % 80)
                let path = "\(folders[k % folders.count])/IMG_\(k).jpg"
                var changed = random(path)
                if generator.next() % 3 == 0, let old = items[path] {
                    // Same capture date, other modification date.
                    changed = item(path, taken: old.date.timeIntervalSinceReferenceDate, modified: Double(generator.next() % 10_000))
                }
                items[path] = changed
                upserts.append(changed)
            }
            index.apply(upserts: upserts.map { IndexEntry(item: $0, isRefined: true) }, for: id)
            expectCoversMatchPages(index, "batch \(batch)")
        }
    }
}

/// Small deterministic generator, so a failure always reproduces.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
