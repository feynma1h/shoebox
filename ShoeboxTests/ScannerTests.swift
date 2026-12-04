import Foundation
import Testing
@testable import Shoebox

struct ScannerTests {
    @Test func ignoresHiddenSystemAndNonMediaFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("keep.jpg")
        try fixture.writeImage("Album/keep.png", type: .png)
        try fixture.write("Album/clip.MOV")
        try fixture.write("raw/shot.CR3")
        // Everything below must be ignored.
        try fixture.write("notes.txt")
        try fixture.write("Album/sidecar.xmp")
        try fixture.write("no-extension")
        try fixture.write("vector.svg")
        try fixture.writeImage(".hidden.jpg")
        try fixture.write("._keep.jpg")
        try fixture.writeImage(".Trashes/501/deleted.jpg")
        try fixture.writeImage(".Spotlight-V100/thumb.jpg")
        try fixture.writeImage(".fseventsd/x.jpg")
        try fixture.writeImage("$RECYCLE.BIN/win.jpg")
        try fixture.writeImage("System Volume Information/sys.jpg")
        try fixture.writeImage(".DocumentRevisions-V100/rev.jpg")
        try fixture.writeImage(".TemporaryItems/tmp.jpg")
        try fixture.writeImage("Bundle.app/Contents/Resources/icon.png", type: .png)

        let outcome = await ScanOutcome.run(root: fixture.drive, sourceID: UUID())

        #expect(outcome.finished)
        #expect(outcome.paths == ["keep.jpg", "Album/keep.png", "Album/clip.MOV", "raw/shot.CR3"])
        #expect(outcome.found == 4)
        #expect(outcome.entries["Album/clip.MOV"]?.item.kind == .video)
        #expect(outcome.entries["raw/shot.CR3"]?.item.kind == .photo)
        #expect(outcome.entries["keep.jpg"]?.item.kind == .photo)
    }

    @Test func classifiesExpectedExtensions() {
        for ext in ["jpg", "jpeg", "heic", "heif", "png", "gif", "tif", "tiff", "webp", "avif",
                    "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2"] {
            #expect(MediaClassifier.kind(forExtension: ext) == .photo, "\(ext)")
        }
        for ext in ["mov", "mp4", "m4v", "avi"] {
            #expect(MediaClassifier.kind(forExtension: ext) == .video, "\(ext)")
        }
        for ext in ["txt", "pdf", "svg", "xmp", "zip", "mp3", ""] {
            #expect(MediaClassifier.kind(forExtension: ext) == nil, "\(ext)")
        }
    }

    @Test func producesRelativePathsAndIdentity() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.writeImage("top.jpg")
        try fixture.writeImage("2024/Trip to Åre/IMG 0001.jpg")
        let sourceID = UUID()

        let outcome = await ScanOutcome.run(root: fixture.drive, sourceID: sourceID)

        let nested = try #require(outcome.entries.values.first { $0.item.filename == "IMG 0001.jpg" }).item
        #expect(nested.relativePath.precomposedStringWithCanonicalMapping == "2024/Trip to Åre/IMG 0001.jpg")
        #expect(nested.folderPath.precomposedStringWithCanonicalMapping == "2024/Trip to Åre")
        #expect(nested.id == "\(sourceID.uuidString)/\(nested.relativePath)")
        #expect(nested.sourceID == sourceID)
        let top = try #require(outcome.entries["top.jpg"]).item
        #expect(top.folderPath == "")
        #expect(top.fileSize > 0)
        // The relative path must lead back to the file.
        #expect(FileManager.default.fileExists(atPath: fixture.drive.appending(path: nested.relativePath).path(percentEncoded: false)))
    }

    @Test func refinesDateAndSizeFromEXIF() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let fileDate = Date(timeIntervalSince1970: 1_700_000_000)
        try fixture.writeImage("exif.jpg", width: 80, height: 40, exifDate: "2019:07:04 12:30:45", modified: fileDate)
        try fixture.writeImage("zoned.jpg", exifDate: "2019:07:04 12:30:45", exifOffset: "+02:00")
        try fixture.writeImage("rotated.jpg", width: 80, height: 40, orientation: 6)
        try fixture.writeImage("plain.png", type: .png, modified: fileDate)

        // Phase 1 alone: file-system dates, nothing refined.
        var quick = SourceScanner()
        quick.refinesMetadata = false
        let phase1 = await ScanOutcome.run(quick, root: fixture.drive, sourceID: UUID())
        #expect(phase1.entries["exif.jpg"]?.item.date == fileDate)
        #expect(phase1.entries["exif.jpg"]?.isRefined == false)
        #expect(phase1.entries["exif.jpg"]?.item.pixelWidth == nil)

        let outcome = await ScanOutcome.run(root: fixture.drive, sourceID: UUID())
        #expect(outcome.finished)
        #expect(outcome.entries.values.filter { !$0.isRefined }.isEmpty)

        var components = DateComponents(year: 2019, month: 7, day: 4, hour: 12, minute: 30, second: 45)
        let local = try #require(Calendar(identifier: .gregorian).date(from: components))
        let exif = try #require(outcome.entries["exif.jpg"]).item
        #expect(exif.date == local)
        #expect(exif.modificationDate == fileDate)
        #expect(exif.pixelWidth == 80)
        #expect(exif.pixelHeight == 40)

        components.timeZone = TimeZone(secondsFromGMT: 7200)
        let zoned = try #require(Calendar(identifier: .gregorian).date(from: components))
        #expect(outcome.entries["zoned.jpg"]?.item.date == zoned)
        // Only a camera time without an offset tag is "floating".
        #expect(outcome.entries["exif.jpg"]?.hasFloatingDate == true)
        #expect(outcome.entries["zoned.jpg"]?.hasFloatingDate == false)
        #expect(outcome.entries["plain.png"]?.hasFloatingDate == false)

        // Dimensions are reported as displayed, i.e. after the quarter turn.
        #expect(outcome.entries["rotated.jpg"]?.item.pixelWidth == 40)
        #expect(outcome.entries["rotated.jpg"]?.item.pixelHeight == 80)

        // No EXIF: the date stays, dimensions are still filled in.
        let plain = try #require(outcome.entries["plain.png"]).item
        #expect(plain.date == fileDate)
        #expect(plain.pixelWidth == 64)
    }

    @Test func parsesEXIFDates() throws {
        let utc = try #require(MetadataReader.exifDate("2021:03:14 01:59:26", subseconds: "50", offset: "+00:00"))
        #expect(abs(utc.timeIntervalSince1970 - 1_615_687_166.5) < 0.001)
        let west = try #require(MetadataReader.exifDate("2021:03:14 01:59:26", offset: "-05:00"))
        #expect(west.timeIntervalSince1970 == 1_615_687_166 + 5 * 3600)
        #expect(MetadataReader.exifDate("0000:00:00 00:00:00") == nil)
        #expect(MetadataReader.exifDate("garbage") == nil)
        #expect(MetadataReader.exifDate("2021:13:40 01:59:26") == nil)
    }

    @Test func incrementalRescanDetectsAddRemoveModify() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let sourceID = UUID()
        let old = Date(timeIntervalSince1970: 1_600_000_000)
        try fixture.writeImage("a.jpg", exifDate: "2015:01:01 10:00:00", modified: old)
        try fixture.writeImage("b.jpg", exifDate: "2016:01:01 10:00:00", modified: old)
        try fixture.writeImage("sub/c.jpg", exifDate: "2017:01:01 10:00:00", modified: old)

        let first = await ScanOutcome.run(root: fixture.drive, sourceID: sourceID)
        #expect(first.paths == ["a.jpg", "b.jpg", "sub/c.jpg"])
        #expect(first.discovered.count == 3)
        #expect(first.refined.count == 3)

        // Nothing changed: nothing is re-reported or re-read.
        let idle = await ScanOutcome.run(root: fixture.drive, sourceID: sourceID, known: first.entries)
        #expect(idle.finished)
        #expect(idle.discovered.isEmpty)
        #expect(idle.refined.isEmpty)
        #expect(idle.removed.isEmpty)
        #expect(idle.found == 3)
        #expect(idle.entries == first.entries)

        // Add one, remove one, modify one.
        try fixture.writeImage("sub/d.jpg", exifDate: "2018:01:01 10:00:00")
        try FileManager.default.removeItem(at: fixture.url("b.jpg"))
        try fixture.writeImage("a.jpg", width: 100, height: 100, exifDate: "2020:02:02 10:00:00", modified: old.addingTimeInterval(60))

        let second = await ScanOutcome.run(root: fixture.drive, sourceID: sourceID, known: first.entries)
        #expect(second.finished)
        #expect(second.paths == ["a.jpg", "sub/c.jpg", "sub/d.jpg"])
        #expect(second.discovered == ["a.jpg", "sub/d.jpg"])
        #expect(second.refined == ["a.jpg", "sub/d.jpg"])
        #expect(second.removed == ["b.jpg"])
        // The untouched file kept its refined metadata verbatim.
        #expect(second.entries["sub/c.jpg"] == first.entries["sub/c.jpg"])
        // The modified file was re-read.
        #expect(second.entries["a.jpg"]?.item.pixelWidth == 100)
        #expect(second.entries["a.jpg"]?.item.date != first.entries["a.jpg"]?.item.date)
    }

    @Test func resumesInterruptedRefinement() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let sourceID = UUID()
        try fixture.writeImage("a.jpg", exifDate: "2015:01:01 10:00:00")

        var quick = SourceScanner()
        quick.refinesMetadata = false
        let phase1 = await ScanOutcome.run(quick, root: fixture.drive, sourceID: sourceID)
        #expect(phase1.entries["a.jpg"]?.isRefined == false)

        // Known-but-unrefined entries are picked up by the next full scan.
        let resumed = await ScanOutcome.run(root: fixture.drive, sourceID: sourceID, known: phase1.entries)
        #expect(resumed.discovered.isEmpty)
        #expect(resumed.refined == ["a.jpg"])
        #expect(resumed.entries["a.jpg"]?.isRefined == true)
    }

    @Test func missingRootIsUnreachableNotEmpty() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let sourceID = UUID()
        let known = ["a.jpg": IndexEntry(item: makeItem(sourceID, "a.jpg", date: 1), isRefined: true)]

        let outcome = await ScanOutcome.run(root: fixture.base.appending(path: "gone"), sourceID: sourceID, known: known)

        #expect(outcome.unreachable)
        #expect(!outcome.finished)
        // A vanished drive must not be mistaken for "every file was deleted".
        #expect(outcome.removed.isEmpty)
        #expect(outcome.entries == known)
    }

    @Test func cancellationStopsTheScan() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for index in 0..<40 { try fixture.write("f\(index).jpg") }

        let task = Task { await ScanOutcome.run(root: fixture.drive, sourceID: UUID()) }
        task.cancel()
        let outcome = await task.value
        #expect(!outcome.finished)
    }
}
