import Foundation
import Testing
@testable import Shoebox

struct IndexTests {
    private func entry(_ item: MediaItem, refined: Bool = false) -> IndexEntry {
        IndexEntry(item: item, isRefined: refined)
    }

    /// a: 2 photos + 1 video in nested folders, plus one at the root.
    private func populated() -> (MediaIndex, UUID) {
        let index = MediaIndex()
        let a = UUID()
        index.apply(upserts: [
            entry(makeItem(a, "root.jpg", date: 50)),
            entry(makeItem(a, "2023/b.jpg", date: 20)),
            entry(makeItem(a, "2023/Trip/a.jpg", date: 10)),
            entry(makeItem(a, "2023/Trip/clip.mov", kind: .video, date: 40)),
            entry(makeItem(a, "2023/Trip/Day 2/z.jpg", date: 30)),
            entry(makeItem(a, "2024/only.mov", kind: .video, date: 60)),
            entry(makeItem(a, "2023 extra/x.jpg", date: 70)),
        ], for: a)
        index.setVisible(true, for: a)
        return (index, a)
    }

    @Test func itemsAreDateAscendingAndFiltered() {
        let (index, a) = populated()
        let all = index.items(in: .everything)
        #expect(all.map(\.relativePath) == [
            "2023/Trip/a.jpg", "2023/b.jpg", "2023/Trip/Day 2/z.jpg", "2023/Trip/clip.mov",
            "root.jpg", "2024/only.mov", "2023 extra/x.jpg",
        ])
        #expect(index.items(in: .source(a)) == all)
        #expect(index.items(in: .everything, filter: .videos).map(\.filename) == ["clip.mov", "only.mov"])
        #expect(index.items(in: .everything, filter: .photos).count == 5)
        #expect(index.items(in: .source(UUID())).isEmpty)
    }

    @Test func folderScopes() {
        let (index, a) = populated()
        func names(_ path: String, _ recursive: Bool, _ filter: MediaFilter = .all) -> [String] {
            index.items(in: .folder(sourceID: a, path: path, recursive: recursive), filter: filter).map(\.filename)
        }
        #expect(names("", true).count == 7)
        #expect(names("", false) == ["root.jpg"])
        #expect(names("2023", false) == ["b.jpg"])
        // "2023 extra" shares a prefix with "2023" but is a sibling, not a child.
        #expect(names("2023", true) == ["a.jpg", "b.jpg", "z.jpg", "clip.mov"])
        #expect(names("2023/Trip", false) == ["a.jpg", "clip.mov"])
        #expect(names("2023/Trip", true) == ["a.jpg", "z.jpg", "clip.mov"])
        #expect(names("2023/Trip", true, .videos) == ["clip.mov"])
        #expect(names("2023/Trip/", true) == names("2023/Trip", true))
        #expect(names("nope", true).isEmpty)
    }

    @Test func subfolderTreeCountsAndCovers() {
        let (index, a) = populated()
        let top = index.subfolders(of: a, path: "")
        #expect(top.map(\.name) == ["2023", "2023 extra", "2024"])
        #expect(top.map(\.itemCount) == [4, 1, 1])
        // Cover = most recent item anywhere below the folder.
        #expect(top[0].cover?.filename == "clip.mov")
        #expect(top[0].sourceID == a)
        #expect(top[0].path == "2023")

        let year = index.subfolders(of: a, path: "2023")
        #expect(year.map(\.path) == ["2023/Trip"])
        #expect(year[0].itemCount == 3)
        let trip = index.subfolders(of: a, path: "2023/Trip")
        #expect(trip.map(\.name) == ["Day 2"])
        #expect(trip[0].itemCount == 1)
        #expect(trip[0].cover?.filename == "z.jpg")
        #expect(index.subfolders(of: a, path: "2023/Trip/Day 2").isEmpty)
        #expect(index.subfolders(of: a, path: "2024").isEmpty)
    }

    @Test func subfoldersSortNaturally() {
        let index = MediaIndex()
        let a = UUID()
        index.apply(upserts: ["Roll 10", "Roll 2", "roll 1"].enumerated().map {
            entry(makeItem(a, "\($1)/x.jpg", date: Double($0)))
        }, for: a)
        index.setVisible(true, for: a)
        #expect(index.subfolders(of: a, path: "").map(\.name) == ["roll 1", "Roll 2", "Roll 10"])
    }

    @Test func mutationsInvalidateCachedQueries() {
        let (index, a) = populated()
        #expect(index.items(in: .everything).count == 7)
        #expect(index.subfolders(of: a, path: "").count == 3)

        // Insert, re-date (refinement) and remove in one batch.
        var redated = makeItem(a, "root.jpg", date: 50)
        redated.date = Date(timeIntervalSinceReferenceDate: 5)
        let changed = index.apply(
            upserts: [entry(makeItem(a, "2025/new.jpg", date: 15)), entry(redated, refined: true)],
            removedPaths: ["2024/only.mov"],
            for: a
        )
        #expect(changed)
        let all = index.items(in: .everything)
        #expect(all.map(\.filename) == ["root.jpg", "a.jpg", "new.jpg", "b.jpg", "z.jpg", "clip.mov", "x.jpg"])
        #expect(all == all.sorted(by: MediaIndex.precedes))
        #expect(index.subfolders(of: a, path: "").map(\.name) == ["2023", "2023 extra", "2025"])
        #expect(index.items(in: .everything, filter: .videos).count == 1)

        // Re-applying identical entries, or only flipping the refined flag, is not a visible change.
        #expect(!index.apply(upserts: [entry(redated, refined: true)], for: a))
        #expect(!index.apply(upserts: [entry(makeItem(a, "2025/new.jpg", date: 15), refined: true)], for: a))
        #expect(index.entries(of: a)["2025/new.jpg"]?.isRefined == true)
    }

    @Test func hiddenSourcesContributeNothing() {
        let (index, a) = populated()
        let b = UUID()
        index.apply(upserts: [entry(makeItem(b, "other.jpg", date: 25))], for: b)
        #expect(index.items(in: .everything).count == 7) // b not visible yet
        #expect(index.setVisible(true, for: b))
        let merged = index.items(in: .everything)
        #expect(merged.count == 8)
        #expect(merged == merged.sorted(by: MediaIndex.precedes))

        #expect(index.setVisible(false, for: a))
        #expect(index.items(in: .everything).map(\.filename) == ["other.jpg"])
        #expect(index.items(in: .source(a)).isEmpty)
        #expect(index.items(in: .folder(sourceID: a, path: "2023", recursive: true)).isEmpty)
        #expect(index.subfolders(of: a, path: "").isEmpty)
        #expect(!index.setVisible(false, for: a))

        // Entries survive in memory, so coming back is instant.
        #expect(index.setVisible(true, for: a))
        #expect(index.items(in: .source(a)).count == 7)
        #expect(index.removeSource(a))
        #expect(index.items(in: .everything).count == 1)
    }

    @Test func largeIndexQueriesStayConsistent() {
        let index = MediaIndex()
        let a = UUID()
        var generator = SystemRandomNumberGenerator()
        let entries = (0..<20_000).map { number in
            entry(makeItem(a, "y\(number % 20)/m\(number % 7)/f\(number).jpg", kind: number % 9 == 0 ? .video : .photo,
                           date: Double(Int.random(in: 0..<5_000, using: &generator))))
        }
        index.setVisible(true, for: a)
        // Delivered in batches, like a scan, with queries in between.
        for start in stride(from: 0, to: entries.count, by: 3_000) {
            index.apply(upserts: Array(entries[start..<min(start + 3_000, entries.count)]), for: a)
            _ = index.items(in: .everything)
        }
        let all = index.items(in: .everything)
        #expect(all.count == 20_000)
        #expect(all == all.sorted(by: MediaIndex.precedes))
        let top = index.subfolders(of: a, path: "")
        #expect(top.count == 20)
        #expect(top.reduce(0) { $0 + $1.itemCount } == 20_000)
        #expect(index.subfolders(of: a, path: "y3").count == 7)
        #expect(index.items(in: .folder(sourceID: a, path: "y3", recursive: true)).count == 1_000)
    }

    // MARK: Snapshots

    @Test func snapshotRoundTrip() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = IndexStore(directory: fixture.storage.appending(path: "Index"))
        let id = UUID()
        var video = makeItem(id, "Åre/clip one.mov", kind: .video, date: 123.456789)
        video.duration = 12.5
        video.pixelWidth = 1920
        video.pixelHeight = 1080
        video.fileSize = 9_876_543_210
        let entries = [
            entry(video, refined: true),
            entry(makeItem(id, "a.jpg", date: -5_000.25)),
            entry(MediaItem(sourceID: id, relativePath: "b/c/d.heic", kind: .photo, fileSize: 0,
                            date: .now, modificationDate: .distantPast, pixelWidth: 3, pixelHeight: 4), refined: true),
        ]

        #expect(await store.load(id) == nil)
        await store.save(entries, for: id)
        let loaded = try #require(await store.load(id))
        #expect(Set(loaded) == Set(entries))
        #expect(loaded.count == entries.count)

        // Empty snapshots are valid too.
        let empty = UUID()
        await store.save([], for: empty)
        #expect(await store.load(empty) == [])

        await store.delete(id)
        #expect(await store.load(id) == nil)
    }

    @Test func corruptOrForeignSnapshotsAreDiscarded() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = IndexStore(directory: fixture.storage.appending(path: "Index"))
        let id = UUID()
        let entries = (0..<50).map { entry(makeItem(id, "f\($0).jpg", date: Double($0)), refined: true) }
        let good = IndexStore.encode(entries, sourceID: id)
        #expect(IndexStore.decode(good, sourceID: id)?.count == 50)

        // Truncated at every interesting length, trailing junk, wrong owner.
        for length in [0, 3, 8, 27, 28, 60, good.count - 1] {
            #expect(IndexStore.decode(good.prefix(length), sourceID: id) == nil, "length \(length)")
        }
        #expect(IndexStore.decode(good + Data([0]), sourceID: id) == nil)
        #expect(IndexStore.decode(good, sourceID: UUID()) == nil)

        // A different format version (bytes 4..<8) is rejected…
        var future = good
        future[4] = UInt8(IndexStore.formatVersion + 1)
        #expect(IndexStore.decode(future, sourceID: id) == nil)

        // …and loading it removes the stale file.
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try future.write(to: store.fileURL(for: id))
        #expect(await store.load(id) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.fileURL(for: id).path(percentEncoded: false)))
    }

    // MARK: Overlapping sources

    @Test func shadowedSourcesAreLeftOutOfEverythingOnly() {
        let outer = UUID(), inner = UUID()
        let index = MediaIndex()
        index.setVisible(true, for: outer)
        index.setVisible(true, for: inner)
        index.apply(upserts: [entry(makeItem(outer, "2021/a.jpg", date: 1)), entry(makeItem(outer, "b.jpg", date: 2))], for: outer)
        index.apply(upserts: [entry(makeItem(inner, "a.jpg", date: 1))], for: inner)
        #expect(index.items(in: .everything).count == 3)

        #expect(index.setShadowed([inner]))
        #expect(index.items(in: .everything).map(\.sourceID) == [outer, outer])
        #expect(index.items(in: .source(inner)).count == 1)
        #expect(!index.setShadowed([inner])) // unchanged
        // A shadowed source that shows nothing anyway changes nothing.
        index.setVisible(false, for: inner)
        #expect(!index.setShadowed([]))
        index.setVisible(true, for: inner)
        #expect(index.items(in: .everything).count == 3)
    }

    // MARK: Batch application at scale

    /// The shape of a real scan of a big drive: 100k items indexed, then
    /// metadata refinement trickling in as batches that fill in dimensions and
    /// move items in time. Every batch must leave the timeline and the folder
    /// tree exactly as a from-scratch rebuild would, and must stay cheap.
    @Test func refinementBatchesStayCorrectAndCheapAtScale() {
        let id = UUID()
        let count = 100_000
        var entries: [IndexEntry] = []
        entries.reserveCapacity(count)
        for i in 0..<count {
            // 200 top-level folders × 7 subfolders, plus some files at the root.
            let path = i % 50 == 0 ? "root\(i).jpg" : "f\(i % 200)/s\(i % 7)/img\(i).jpg"
            entries.append(entry(makeItem(id, path, kind: i % 9 == 0 ? .video : .photo, date: Double(i) * 10)))
        }
        let index = MediaIndex()
        index.setVisible(true, for: id)
        // Discovery arrives in batches too.
        for start in stride(from: 0, to: count, by: 5_000) {
            #expect(index.apply(upserts: Array(entries[start..<start + 5_000]), for: id))
            if start == 20_000 {
                // Queried mid-scan: later batches must patch these, not ignore them.
                #expect(index.items(in: .source(id)).count == 25_000)
                #expect(index.subfolders(of: id, path: "").count == 196) // f0, f50, f100, f150 only ever get root files
            }
        }
        var expected = Dictionary(uniqueKeysWithValues: entries.map { ($0.item.relativePath, $0.item) })

        func rebuilt() -> MediaIndex {
            let fresh = MediaIndex()
            fresh.setVisible(true, for: id)
            fresh.replaceAll(expected.values.map { IndexEntry(item: $0, isRefined: true) }, for: id)
            return fresh
        }
        func expectMatchesRebuild(_ label: String) {
            let fresh = rebuilt()
            #expect(index.items(in: .source(id)) == fresh.items(in: .source(id)), "\(label): timeline")
            #expect(index.items(in: .everything, filter: .videos) == fresh.items(in: .everything, filter: .videos), "\(label): videos")
            for folder in ["", "f0", "f3", "f199", "f3/s3"] {
                #expect(index.subfolders(of: id, path: folder) == fresh.subfolders(of: id, path: folder), "\(label): folders of '\(folder)'")
            }
            for sort in MediaSort.allCases {
                for nested in [true, false] {
                    let rule = FolderCoverRule(sort: sort, includesSubfolders: nested)
                    #expect(index.subfolders(of: id, path: "", covers: rule) == fresh.subfolders(of: id, path: "", covers: rule), "\(label): \(rule)")
                }
            }
            let recursive = LibraryScope.folder(sourceID: id, path: "f3", recursive: true)
            #expect(index.items(in: recursive) == fresh.items(in: recursive), "\(label): folder scope")
        }
        expectMatchesRebuild("after discovery")

        let clock = ContinuousClock()
        var spent = Duration.zero
        let batches = 60, batchSize = 250
        for batch in 0..<batches {
            var upserts: [IndexEntry] = []
            for k in 0..<batchSize {
                // 7919 is coprime to the count, so every pick is a different item.
                let i = ((batch * batchSize + k) * 7919) % count
                var refined = entries[i]
                refined.isRefined = true
                refined.item.pixelWidth = 4000
                refined.item.pixelHeight = 3000
                switch k % 4 {
                case 0: break // dimensions only: the date (and position) stays
                case 1: refined.item.date = refined.item.date.addingTimeInterval(-Double(k * 37 + 1)) // a bit earlier
                case 2: refined.item.date = refined.item.date.addingTimeInterval(-3_000_000) // far back: covers change
                default: refined.item.date = refined.item.date.addingTimeInterval(2_000_000) // far ahead: becomes a cover
                }
                upserts.append(refined)
                expected[refined.item.relativePath] = refined.item
            }
            var changed = false
            spent += clock.measure {
                changed = index.apply(upserts: upserts, for: id)
                // What the UI does on each revision bump.
                _ = index.items(in: .source(id))
                _ = index.subfolders(of: id, path: "")
            }
            #expect(changed)
            // Re-applying the same batch is a no-op.
            if batch == 0 { #expect(!index.apply(upserts: upserts, for: id)) }
            if batch % 20 == 19 { expectMatchesRebuild("after batch \(batch)") }
        }
        let items = index.items(in: .source(id))
        #expect(items.count == count)
        #expect(zip(items, items.dropFirst()).allSatisfy { MediaIndex.precedes($0, $1) })

        // Removals (files deleted between scans) take the same path.
        let gone = stride(from: 0, to: count, by: 211).map { entries[$0].item.relativePath }
        for path in gone { expected[path] = nil }
        #expect(index.apply(upserts: [], removedPaths: gone, for: id))
        #expect(index.items(in: .source(id)).count == count - gone.count)
        expectMatchesRebuild("after removals")

        // Generous: this is a debug build on a shared CI machine. The point is
        // to catch a return to per-batch work that is quadratic or worse.
        #expect(spent < .seconds(30), "applying \(batches) batches took \(spent)")
    }

    // MARK: Floating dates

    @Test func floatingDatesKeepTheirWallClockAcrossTimeZones() throws {
        let id = UUID()
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = berlin
        // 23:30 on a summer evening in Berlin (UTC+2), read from a camera without a zone.
        let evening = try #require(calendar.date(from: DateComponents(year: 2019, month: 7, day: 4, hour: 23, minute: 30, second: 15)))
        let parsed = try #require(MetadataReader.parseExifDate("2019:07:04 23:30:15", zone: berlin))
        #expect(parsed == MetadataReader.ExifDate(date: evening, isFloating: true))
        // With an offset tag the instant is exact and the zone irrelevant.
        let exact = try #require(MetadataReader.parseExifDate("2019:07:04 23:30:15", offset: "+02:00", zone: tokyo))
        #expect(exact == MetadataReader.ExifDate(date: evening, isFloating: false))

        let floating = IndexEntry(item: makeItem(id, "floating.jpg", date: evening.timeIntervalSinceReferenceDate), isRefined: true, hasFloatingDate: true)
        let absolute = IndexEntry(item: makeItem(id, "absolute.jpg", date: evening.timeIntervalSinceReferenceDate), isRefined: true)
        let data = IndexStore.encode([floating, absolute], sourceID: id, timeZone: berlin)

        // Same zone: bit-for-bit round trip.
        #expect(Set(try #require(IndexStore.decode(data, sourceID: id, timeZone: berlin))) == [floating, absolute])

        // The device moved to Tokyo: the floating photo is still "4 July, 23:30"
        // there (not 5 July, 06:30); the one with a known instant did not move.
        let moved = try #require(IndexStore.decode(data, sourceID: id, timeZone: tokyo))
        let movedFloating = try #require(moved.first { $0.item.relativePath == "floating.jpg" })
        calendar.timeZone = tokyo
        let reading = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: movedFloating.item.date)
        #expect([reading.year, reading.month, reading.day, reading.hour, reading.minute, reading.second] == [2019, 7, 4, 23, 30, 15])
        #expect(movedFloating.hasFloatingDate)
        #expect(movedFloating.item.modificationDate == floating.item.modificationDate)
        #expect(moved.first { $0.item.relativePath == "absolute.jpg" } == absolute)

        // And back again lands on the original instant.
        let back = try #require(IndexStore.decode(IndexStore.encode(moved, sourceID: id, timeZone: tokyo), sourceID: id, timeZone: berlin))
        #expect(Set(back) == [floating, absolute])
    }

    @Test func version1SnapshotsStillLoad() throws {
        let id = UUID()
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let entries = [entry(makeItem(id, "a/b.jpg", date: 42.5), refined: true), entry(makeItem(id, "c.mov", kind: .video, date: 7))]
        var data = IndexStore.encode(entries, sourceID: id, timeZone: zone)
        // Version 1 = the same layout without the zone name in the header
        // (magic 4, version 4, source id 16, [zone length 2, zone], count, entries).
        let zoneLength = zone.identifier.utf8.count
        data.removeSubrange(24..<(26 + zoneLength))
        data.replaceSubrange(4..<8, with: [1, 0, 0, 0])
        let other = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(Set(try #require(IndexStore.decode(data, sourceID: id, timeZone: other))) == Set(entries))
        // Unknown future versions are rejected.
        data.replaceSubrange(4..<8, with: [9, 0, 0, 0])
        #expect(IndexStore.decode(data, sourceID: id) == nil)
    }
}
