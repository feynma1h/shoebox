import CoreGraphics
import Foundation
import Testing
@testable import Shoebox

struct ThumbnailTests {
    private func request(_ fixture: Fixture, _ path: String, kind: MediaKind = .photo, size: Int, source: UUID = UUID()) throws -> ThumbnailRequest {
        let url = fixture.url(path)
        let modified = try #require(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let item = MediaItem(sourceID: source, relativePath: path, kind: kind, fileSize: 1, date: modified, modificationDate: modified)
        return ThumbnailRequest(item: item, url: url, maxPixelSize: size)
    }

    private func thumbnailer(_ fixture: Fixture, maxConcurrent: Int? = nil) -> Thumbnailer {
        Thumbnailer(directory: fixture.storage.appending(path: "Thumbnails"), diskLimit: 1 << 30, maxConcurrent: maxConcurrent)
    }

    /// Average colour of a small square around a point given in unit coordinates (origin top-left).
    private func isRed(_ image: CGImage, x: Double, y: Double) throws -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        // Draw so that the wanted source pixel lands on our single destination pixel.
        let px = x * Double(image.width), py = (1 - y) * Double(image.height)
        context.draw(image, in: CGRect(x: -px, y: -py, width: Double(image.width), height: Double(image.height)))
        return pixel[0] > 150 && pixel[2] < 100
    }

    @Test func generatesAtTierSizeAndCachesInMemoryAndOnDisk() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("big.jpg", width: 1600, height: 1200)
        let source = UUID()
        let small = try request(fixture, "big.jpg", size: 200, source: source)
        #expect(small.tier == 256)

        let first = thumbnailer(fixture)
        let image = try #require(await first.thumbnail(for: small))
        #expect(max(image.width, image.height) == 256)
        #expect(image.width > image.height)
        #expect(await first.statistics == .init(rendered: 1, diskHits: 0))

        // Same tier, different requested size: served from memory, no new work.
        let again = try #require(await first.thumbnail(for: try request(fixture, "big.jpg", size: 256, source: source)))
        #expect(again === image)
        #expect(await first.statistics == .init(rendered: 1, diskHits: 0))
        #expect(first.memory.image(forKey: small.cacheKey) != nil)
        #expect(await first.disk.totalSize() > 0)

        // A fresh instance (≈ next launch) finds it on disk instead of decoding the original.
        let second = thumbnailer(fixture)
        let fromDisk = try #require(await second.thumbnail(for: small))
        #expect(max(fromDisk.width, fromDisk.height) == 256)
        #expect(await second.statistics == .init(rendered: 0, diskHits: 1))

        // Another tier is a separate entry.
        let medium = try #require(await second.thumbnail(for: try request(fixture, "big.jpg", size: 400, source: source)))
        #expect(max(medium.width, medium.height) == 512)
        #expect(await second.statistics == .init(rendered: 1, diskHits: 1))
    }

    @Test func largeRequestsBypassTheDiskCache() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("big.jpg", width: 3000, height: 2000)
        let viewer = try request(fixture, "big.jpg", size: 2048)
        #expect(viewer.tier == nil)

        let thumbnailer = thumbnailer(fixture)
        let image = try #require(await thumbnailer.thumbnail(for: viewer))
        #expect(max(image.width, image.height) == 2048)
        #expect(await thumbnailer.disk.totalSize() == 0)
        // Still memory-cached.
        _ = await thumbnailer.thumbnail(for: viewer)
        #expect(await thumbnailer.statistics.rendered == 1)
    }

    @Test func appliesOrientation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // Stored landscape (red left, blue right), tagged "rotate 90° CW to display".
        try fixture.writeImage("rotated.jpg", width: 800, height: 400, orientation: 6)
        try fixture.writeImage("upright.jpg", width: 800, height: 400)
        let thumbnailer = thumbnailer(fixture)

        let upright = try #require(await thumbnailer.thumbnail(for: try request(fixture, "upright.jpg", size: 256)))
        #expect(upright.width == 256 && upright.height == 128)
        #expect(try isRed(upright, x: 0.25, y: 0.5))
        #expect(try !isRed(upright, x: 0.75, y: 0.5))

        let rotated = try #require(await thumbnailer.thumbnail(for: try request(fixture, "rotated.jpg", size: 256)))
        #expect(rotated.width == 128 && rotated.height == 256)
        // The stored left edge ends up at the top.
        #expect(try isRed(rotated, x: 0.5, y: 0.25))
        #expect(try !isRed(rotated, x: 0.5, y: 0.75))
    }

    @Test func smallImagesAreNotUpscaled() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("tiny.png", type: .png, width: 40, height: 30)
        let image = try #require(await thumbnailer(fixture).thumbnail(for: try request(fixture, "tiny.png", size: 256)))
        #expect(image.width == 40 && image.height == 30)
    }

    @Test func concurrentRequestsForTheSameThumbnailShareOneDecode() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("big.jpg", width: 2400, height: 1600)
        let thumbnailer = thumbnailer(fixture)
        let request = try request(fixture, "big.jpg", size: 512)

        let images = await withTaskGroup(of: CGImage?.self) { group in
            for _ in 0..<8 { group.addTask { await thumbnailer.thumbnail(for: request) } }
            var images: [CGImage?] = []
            for await image in group { images.append(image) }
            return images
        }
        #expect(images.count == 8)
        #expect(images.allSatisfy { $0 != nil })
        #expect(await thumbnailer.statistics.rendered == 1)
    }

    @Test func cancelledRequestsDoNoWork() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = UUID()
        var requests: [ThumbnailRequest] = []
        for index in 0..<6 {
            try fixture.writeImage("p\(index).jpg", width: 1200, height: 900)
            requests.append(try request(fixture, "p\(index).jpg", size: 256, source: source))
        }
        let thumbnailer = thumbnailer(fixture, maxConcurrent: 1)

        // These child tasks cannot start before this (main-actor) function
        // suspends, so the cancellations below land while they are still queued.
        let tasks = requests.map { request in Task { await thumbnailer.thumbnail(for: request) } }
        for task in tasks.dropFirst() { task.cancel() }

        #expect(await tasks[0].value != nil)
        for task in tasks.dropFirst() { #expect(await task.value == nil) }
        #expect(await thumbnailer.statistics.rendered == 1)

        // Cancellation must not poison the key: asking again works.
        #expect(await thumbnailer.thumbnail(for: requests[3]) != nil)
        #expect(await thumbnailer.statistics.rendered == 2)
    }

    @Test func boundedConcurrencyStillCompletesEveryRequest() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let source = UUID()
        var requests: [ThumbnailRequest] = []
        for index in 0..<24 {
            try fixture.writeImage("p\(index).jpg", width: 400, height: 300)
            requests.append(try request(fixture, "p\(index).jpg", size: 256, source: source))
        }
        let thumbnailer = thumbnailer(fixture, maxConcurrent: 2)
        let produced = await withTaskGroup(of: Bool.self) { group in
            for request in requests { group.addTask { await thumbnailer.thumbnail(for: request) != nil } }
            var count = 0
            for await succeeded in group where succeeded { count += 1 }
            return count
        }
        #expect(produced == 24)
        #expect(await thumbnailer.statistics.rendered == 24)
    }

    @Test func unreadableFilesFailOnceAndMissingFilesAreRetried() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("broken.jpg")
        let thumbnailer = thumbnailer(fixture)
        let broken = try request(fixture, "broken.jpg", size: 256)
        #expect(await thumbnailer.thumbnail(for: broken) == nil)
        #expect(await thumbnailer.thumbnail(for: broken) == nil)

        // A file that is not there (drive unplugged) is not remembered as bad.
        try fixture.writeImage("later.jpg")
        let later = try request(fixture, "later.jpg", size: 256)
        let parked = fixture.url("parked.bin")
        try FileManager.default.moveItem(at: fixture.url("later.jpg"), to: parked)
        #expect(await thumbnailer.thumbnail(for: later) == nil)
        try FileManager.default.moveItem(at: parked, to: fixture.url("later.jpg"))
        #expect(await thumbnailer.thumbnail(for: later) != nil)
    }

    @Test func clearingAndPerSourceRemoval() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("a.jpg", width: 800, height: 600)
        let keep = UUID(), drop = UUID()
        let thumbnailer = thumbnailer(fixture)
        let kept = try request(fixture, "a.jpg", size: 256, source: keep)
        _ = await thumbnailer.thumbnail(for: kept)
        _ = await thumbnailer.thumbnail(for: try request(fixture, "a.jpg", size: 256, source: drop))
        let both = await thumbnailer.disk.totalSize()
        #expect(both > 0)

        await thumbnailer.removeCachedThumbnails(forSource: drop)
        let one = await thumbnailer.disk.totalSize()
        #expect(one > 0 && one < both)

        await thumbnailer.clear()
        #expect(await thumbnailer.disk.totalSize() == 0)
        #expect(thumbnailer.memory.image(forKey: kept.cacheKey) == nil)
        // And it regenerates afterwards.
        #expect(await thumbnailer.thumbnail(for: kept) != nil)
    }

    @Test func diskCacheEvictsOldestBeyondItsLimit() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let directory = fixture.storage.appending(path: "Thumbnails")
        let image = try Fixture.makeImage(width: 256, height: 256)
        let probe = ThumbnailDiskCache(directory: directory, byteLimit: .max)
        let source = UUID()
        await probe.store(image, key: "probe", sourceID: source)
        let fileSize = await probe.totalSize()
        #expect(fileSize > 0)
        await probe.removeAll()

        // Room for about five files; write ten with increasing ages.
        let cache = ThumbnailDiskCache(directory: directory, byteLimit: fileSize * 5 + fileSize / 2)
        for index in 0..<10 {
            await cache.store(image, key: "k\(index)", sourceID: source)
            let age = Date.now.addingTimeInterval(Double(index - 10) * 3_600)
            try FileManager.default.setAttributes(
                [.modificationDate: age],
                ofItemAtPath: cache.fileURL(key: "k\(index)", sourceID: source).path(percentEncoded: false)
            )
        }
        await cache.trimNow()

        #expect(await cache.totalSize() <= cache.byteLimit)
        // Oldest gone, newest kept.
        #expect(await cache.read(key: "k0", sourceID: source) == nil)
        #expect(await cache.read(key: "k9", sourceID: source) != nil)
    }

    @Test func videoThumbnailAndDetails() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try await fixture.writeVideo("clip.mov")
        let thumbnailer = thumbnailer(fixture)

        let image = try #require(await thumbnailer.thumbnail(for: try request(fixture, "clip.mov", kind: .video, size: 256)))
        #expect(image.width == 256 && image.height == 192)

        let basics = try #require(await MetadataReader.videoBasics(at: fixture.url("clip.mov")))
        #expect(basics.pixelWidth == 320 && basics.pixelHeight == 240)
        #expect(abs((basics.duration ?? 0) - 2.0) < 0.2)

        let details = await MetadataReader.details(at: fixture.url("clip.mov"), kind: .video)
        #expect(details.videoCodec == "H.264")
        #expect(details.pixelWidth == 320)
        #expect(abs((details.frameRate ?? 0) - 15) < 1)
        #expect(abs((details.duration ?? 0) - 2.0) < 0.2)
    }

    @Test func thumbnailsOfARemovedSourceAreNeverWrittenAgain() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let keep = UUID(), drop = UUID()
        let thumbnailer = thumbnailer(fixture, maxConcurrent: 2)
        var dropped: [ThumbnailRequest] = []
        for index in 0..<12 {
            try fixture.writeImage("p\(index).jpg", width: 900, height: 600)
            dropped.append(try request(fixture, "p\(index).jpg", size: 512, source: drop))
        }
        let kept = try request(fixture, "p0.jpg", size: 512, source: keep)
        _ = await thumbnailer.thumbnail(for: kept)
        let baseline = await thumbnailer.disk.totalSize()
        #expect(baseline > 0)

        // Renders are queued and in flight when the source is removed.
        async let rendering: Int = withTaskGroup(of: Bool.self) { group in
            for request in dropped {
                group.addTask { await thumbnailer.thumbnail(for: request) != nil }
            }
            var finished = 0
            for await _ in group { finished += 1 }
            return finished
        }
        await thumbnailer.removeCachedThumbnails(forSource: drop)
        #expect(await rendering == dropped.count)

        // Whatever was mid-decode or mid-write, nothing of the source is left
        // or comes back, on disk or in memory …
        let sourceFolder = thumbnailer.disk.fileURL(key: "x", sourceID: drop).deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: sourceFolder.path(percentEncoded: false)))
        #expect(await thumbnailer.disk.totalSize() == baseline)
        #expect(await thumbnailer.thumbnail(for: dropped[0]) == nil)
        let image = try Fixture.makeImage(width: 32, height: 32)
        await thumbnailer.disk.store(image, key: dropped[0].cacheKey, sourceID: drop)
        #expect(!FileManager.default.fileExists(atPath: sourceFolder.path(percentEncoded: false)))
        #expect(await thumbnailer.disk.totalSize() == baseline)
        // … and other sources are unaffected.
        #expect(await thumbnailer.thumbnail(for: kept) != nil)
        let root = thumbnailer.disk.directory
        #expect(try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
