import AVFoundation
import Foundation
import Testing
@testable import Shoebox

struct VideoEditExportTests {
    @Test func exportsOnlyTheTrimmedPartAndPlacesItAsACopy() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try await fixture.writeVideo("Clips/walk.mov")
        let dated = Date(timeIntervalSinceReferenceDate: 600_000_000)
        try fixture.setModified(dated, "Clips/walk.mov")

        var recipe = EditRecipe()
        recipe.trim = VideoTrim(start: 0.5, end: 1.5)
        let exported = try await VideoEditExport.export(sourceURL: original, recipe: recipe)
        #expect(exported.pixelSize == nil) // passed through
        #expect(exported.fileExtension == "mov")
        #expect(abs(exported.duration - 1.0) < 0.15)

        let placed = try MediaFileOperations.placeEditedCopy(exported.url, nextTo: original, extension: exported.fileExtension)
        #expect(placed.url.lastPathComponent == "walk copy.mov")
        #expect(abs(placed.modificationDate.timeIntervalSince(dated)) < 1)
        // The temporary folder is gone and the original is untouched (2 s).
        #expect(!FileManager.default.fileExists(atPath: exported.url.deletingLastPathComponent().path(percentEncoded: false)))
        let copyLength = try await AVURLAsset(url: placed.url).load(.duration).seconds
        let originalLength = try await AVURLAsset(url: original).load(.duration).seconds
        #expect(abs(copyLength - 1.0) < 0.15)
        #expect(abs(originalLength - 2.0) < 0.1)
    }

    @Test func aTrimPastTheEndIsClampedToTheFile() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try await fixture.writeVideo("clip.mov")
        var recipe = EditRecipe()
        recipe.trim = VideoTrim(start: 1.2, end: 30)
        let exported = try await VideoEditExport.export(sourceURL: original, recipe: recipe)
        defer { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) }
        #expect(abs(exported.duration - 0.8) < 0.15)
    }

    @Test func pictureEditsAreRenderedIntoTheCopy() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try await fixture.writeVideo("clip.mov") // 320 × 240, flat grey frames
        var recipe = EditRecipe()
        recipe.crop = EditCropRect(x: 0, y: 0, width: 0.5, height: 0.5)
        recipe[.warmth] = 1
        let exported = try await VideoEditExport.export(sourceURL: original, recipe: recipe)
        defer { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) }
        #expect(exported.pixelSize == CGSize(width: 160, height: 120))

        let asset = AVURLAsset(url: exported.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == CGSize(width: 160, height: 120))
        let generator = AVAssetImageGenerator(asset: asset)
        let frame = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        let (r, _, b) = Self.rgb(frame)
        #expect(r > b + 20) // warmed: the grey turned orange
    }

    @Test func aMutedCopyHasNoSound() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = try await fixture.writeVideo("clip.mov")
        var recipe = EditRecipe()
        recipe.isMuted = true
        recipe.trim = VideoTrim(start: 0.5, end: 1.5)
        let exported = try await VideoEditExport.export(sourceURL: original, recipe: recipe)
        defer { try? FileManager.default.removeItem(at: exported.url.deletingLastPathComponent()) }
        let asset = AVURLAsset(url: exported.url)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
        #expect(abs(exported.duration - 1.0) < 0.15)
    }

    @Test func aTrimmedVideosThumbnailComesFromTheTrimStart() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // Each frame of the fixture is a flat grey that gets lighter over time.
        let url = try await fixture.writeVideo("clip.mov")
        let early = try #require(await ThumbnailRenderer.video(at: url, maxPixelSize: 64, trimStart: 0))
        let late = try #require(await ThumbnailRenderer.video(at: url, maxPixelSize: 64, trimStart: 1.6))
        #expect(Self.brightness(late) > Self.brightness(early) + 30)
    }

    @Test @MainActor func trimmedPlaybackCountsFromTheTrimStart() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let item = MediaItem(sourceID: UUID(), relativePath: "clip.mov", kind: .video, fileSize: 10,
                             date: .now, modificationDate: .now, duration: 6)
        var recipe = EditRecipe()
        recipe.trim = VideoTrim(start: 1.5, end: 40)
        let playback = VideoPlayback(item: item, url: fixture.url("clip.mov"), recipe: recipe)
        defer { playback.teardown() }
        #expect(playback.trim == VideoTrim(start: 1.5, end: 6))
        #expect(playback.duration == 4.5)
        #expect(playback.currentTime == 0)
    }

    private static func rgb(_ image: CGImage) -> (Int, Int, Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private static func brightness(_ image: CGImage) -> Int {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])
    }
}
