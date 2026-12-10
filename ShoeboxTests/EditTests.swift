import CoreGraphics
import CoreImage
import Foundation
import SwiftUI
import Testing
@testable import Shoebox

/// A bitmap with a red top-left quadrant on mid grey, and pixel reads from any CGImage.
private enum TestImage {
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static func quadrant(width: Int = 80, height: Int = 60) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1))
        // CoreGraphics' origin is bottom-left: the top half is y ≥ height / 2.
        context.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height - height / 2))
        return context.makeImage()!
    }

    static func gradient(width: Int = 64, height: Int = 64) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for x in 0..<width {
            let v = CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(CGColor(srgbRed: v, green: v * 0.8 + 0.1, blue: 1 - v * 0.5, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        return context.makeImage()!
    }

    /// RGBA bytes of the whole image, rows top to bottom.
    static func pixels(_ image: CGImage) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    /// (r, g, b) at unit coordinates, origin top-left.
    static func color(_ image: CGImage, x: Double, y: Double) -> (r: Int, g: Int, b: Int) {
        let data = pixels(image)
        let px = min(Int(x * Double(image.width)), image.width - 1)
        let py = min(Int(y * Double(image.height)), image.height - 1)
        let index = (py * image.width + px) * 4
        return (Int(data[index]), Int(data[index + 1]), Int(data[index + 2]))
    }

    static func isRed(_ image: CGImage, x: Double, y: Double) -> Bool {
        let c = color(image, x: x, y: y)
        return c.r > 150 && c.g < 90 && c.b < 90
    }

    static func meanBrightness(_ image: CGImage) -> Double {
        let data = pixels(image)
        var total = 0
        for index in stride(from: 0, to: data.count, by: 4) { total += Int(data[index]) + Int(data[index + 1]) + Int(data[index + 2]) }
        return Double(total) / Double(data.count / 4 * 3)
    }
}

private func makeItem(source: UUID = UUID(), path: String = "DCIM/IMG_0001.jpg", size: Int64 = 1000,
                      modified: Date = Date(timeIntervalSinceReferenceDate: 700_000_000.25)) -> MediaItem {
    MediaItem(sourceID: source, relativePath: path, kind: .photo, fileSize: size, date: modified, modificationDate: modified)
}

private func sampleRecipe() -> EditRecipe {
    var recipe = EditRecipe()
    recipe[.exposure] = 0.4
    recipe[.warmth] = -0.2
    recipe.filter = .dramaticCool
    recipe.filterIntensity = 0.6
    recipe.quarterTurns = 1
    recipe.straighten = -3.5
    recipe.crop = EditCropRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)
    recipe.cropAspect = .ratio4x3
    recipe.auto = AutoEnhancement(steps: [.init(filter: "CIVibrance", parameters: ["inputAmount": [0.2]])])
    return recipe
}

// MARK: - Recipe

struct EditRecipeTests {
    @Test func newRecipeIsIdentity() {
        let recipe = EditRecipe()
        #expect(recipe.isIdentity)
        #expect(!recipe.hasColorChanges)
        #expect(!recipe.hasGeometryChanges)
    }

    @Test func zeroAdjustmentsAndFullCropStayIdentity() {
        var recipe = EditRecipe()
        recipe[.contrast] = 0.3
        recipe[.contrast] = 0
        recipe.crop = .full
        recipe.quarterTurns = 4
        recipe.filterIntensity = 0.4 // no filter chosen
        #expect(recipe.adjustments.isEmpty)
        #expect(recipe.isIdentity)
    }

    @Test func adjustmentsAreClampedToTheirRange() {
        var recipe = EditRecipe()
        recipe[.exposure] = 3
        recipe[.sharpness] = -1
        #expect(recipe[.exposure] == 1)
        #expect(recipe[.sharpness] == 0)
    }

    @Test func roundTripsThroughJSONAndDigestIsStable() throws {
        let recipe = sampleRecipe()
        let data = try JSONEncoder().encode(recipe)
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: data)
        #expect(decoded == recipe)
        #expect(decoded.digest == recipe.digest)
        var other = recipe
        other[.exposure] = 0.41
        #expect(other.digest != recipe.digest)
    }

    @Test func decodingToleratesMissingFieldsAndUnknownFilters() throws {
        let minimal = try JSONDecoder().decode(EditRecipe.self, from: Data(#"{"adjustments":{"contrast":0.5}}"#.utf8))
        #expect(minimal[.contrast] == 0.5)
        #expect(minimal.filter == .original)
        #expect(minimal.autoIntensity == 1)
        let future = try JSONDecoder().decode(EditRecipe.self, from: Data(#"{"filter":"someFutureLook","straighten":2}"#.utf8))
        #expect(future.filter == .original)
        #expect(future.straighten == 2)
    }
}

// MARK: - Store

struct EditStoreTests {
    @Test func savesAndReloadsFromDisk() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let directory = fixture.storage.appending(path: "Edits")
        let item = makeItem()
        let recipe = sampleRecipe()

        let store = EditStore(directory: directory)
        #expect(store.recipe(for: item) == nil)
        #expect(!store.isEdited(item))
        store.save(recipe, for: item)
        #expect(store.recipe(for: item) == recipe)
        #expect(store.isEdited(item))
        #expect(store.editKey(for: item) == recipe.digest)
        await store.flush()

        // A new instance (≈ next launch) reads the same recipe from Application Support.
        let reopened = EditStore(directory: directory)
        #expect(reopened.recipe(for: item) == recipe)
        // Other items of the same source are unaffected.
        #expect(reopened.recipe(for: makeItem(source: item.sourceID, path: "DCIM/IMG_0002.jpg")) == nil)
    }

    @Test func aChangedFileDropsItsEdit() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let directory = fixture.storage.appending(path: "Edits")
        let item = makeItem()
        let store = EditStore(directory: directory)
        store.save(sampleRecipe(), for: item)

        let resized = makeItem(source: item.sourceID, path: item.relativePath, size: item.fileSize + 1,
                               modified: item.modificationDate)
        let touched = makeItem(source: item.sourceID, path: item.relativePath, size: item.fileSize,
                               modified: item.modificationDate.addingTimeInterval(5))
        #expect(store.recipe(for: resized) == nil)
        // The stale entry is gone, even for the original identity.
        #expect(store.recipe(for: item) == nil)

        store.save(sampleRecipe(), for: item)
        #expect(store.recipe(for: touched) == nil)
        await store.flush()
        #expect(EditStore(directory: directory).recipe(for: item) == nil)
    }

    @Test func revertAndIdentitySaveRemoveTheEntry() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let directory = fixture.storage.appending(path: "Edits")
        let item = makeItem()
        let store = EditStore(directory: directory)

        store.save(sampleRecipe(), for: item)
        store.revert(item)
        #expect(store.recipe(for: item) == nil)
        await store.flush()
        // The last edit of a source gone: its file is removed.
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        #expect(files.isEmpty)

        store.save(sampleRecipe(), for: item)
        store.save(EditRecipe(), for: item)
        #expect(store.recipe(for: item) == nil)
    }

    @Test func videosKeepTheirTrim() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let directory = fixture.storage.appending(path: "Edits")
        let store = EditStore(directory: directory)
        let video = MediaItem(sourceID: UUID(), relativePath: "clip.mov", kind: .video, fileSize: 10,
                              date: .distantPast, modificationDate: .distantPast, duration: 12)
        #expect(store.trim(for: video) == nil)
        #expect(store.playbackDuration(of: video) == 12)

        var recipe = EditRecipe()
        recipe.trim = VideoTrim(start: 2, end: 7.5)
        store.save(recipe, for: video)
        #expect(store.trim(for: video) == VideoTrim(start: 2, end: 7.5))
        #expect(store.playbackDuration(of: video) == 5.5)
        await store.flush()
        #expect(EditStore(directory: directory).trim(for: video) == VideoTrim(start: 2, end: 7.5))

        // A trim stored past the end of the file counts only what is there.
        recipe.trim = VideoTrim(start: 10, end: 40)
        store.save(recipe, for: video)
        #expect(store.playbackDuration(of: video) == 2)

        // A photo never has a trim.
        let photo = makeItem()
        store.save(recipe, for: photo)
        #expect(store.trim(for: photo) == nil)
    }

    @Test func waitForChangeResumesOnSave() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = EditStore(directory: fixture.storage.appending(path: "Edits"))
        let item = makeItem()
        let waiter = Task { await store.waitForChange(of: item.id) }
        try await Task.sleep(for: .milliseconds(50))
        store.save(sampleRecipe(), for: item)
        await waiter.value // would hang if not resumed

        // Cancellation also ends the wait.
        let cancelled = Task { await store.waitForChange(of: item.id) }
        try await Task.sleep(for: .milliseconds(20))
        cancelled.cancel()
        await cancelled.value
    }

    @Test func thumbnailCacheKeyFollowsTheEdit() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = EditStore(directory: fixture.storage.appending(path: "Edits"))
        let item = makeItem()
        let url = fixture.url(item.relativePath)
        let plain = ThumbnailRequest(item: item, url: url, maxPixelSize: 256, edits: store).cacheKey
        store.save(sampleRecipe(), for: item)
        let edited = ThumbnailRequest(item: item, url: url, maxPixelSize: 256, edits: store)
        #expect(edited.edit == sampleRecipe())
        #expect(edited.cacheKey != plain)
        store.revert(item)
        #expect(ThumbnailRequest(item: item, url: url, maxPixelSize: 256, edits: store).cacheKey == plain)
    }
}

// MARK: - Rendering

struct EditRendererTests {
    @Test func identityRecipeRendersUnchanged() throws {
        let image = TestImage.quadrant()
        #expect(EditRenderer.render(image, recipe: EditRecipe()) === image)
        let input = CIImage(cgImage: image)
        #expect(EditRenderer.apply(EditRecipe(), to: input) === input)
    }

    @Test func colourChainWithNeutralValuesKeepsPixels() throws {
        // Force the full chain (a 0-strength filter and a full crop) and compare pixels.
        let image = TestImage.gradient()
        var recipe = EditRecipe()
        recipe[.exposure] = 0.0001 // below the threshold that counts as a change
        let colour = EditRenderer.applyColor(recipe, to: CIImage(cgImage: image))
        let geometry = EditRenderer.applyGeometry(recipe, to: colour, includeCrop: true)
        let output = try #require(EditRenderer.makeCGImage(geometry, colorSpace: image.colorSpace))
        #expect(output.width == image.width && output.height == image.height)
        let a = TestImage.pixels(image), b = TestImage.pixels(output)
        let worst = zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(worst <= 1)
    }

    @Test func exposureBrightensAndBlackPointDarkens() throws {
        let image = TestImage.gradient()
        var brighter = EditRecipe()
        brighter[.exposure] = 0.5
        var darker = EditRecipe()
        darker[.blackPoint] = 0.8
        let base = TestImage.meanBrightness(image)
        #expect(TestImage.meanBrightness(try #require(EditRenderer.render(image, recipe: brighter))) > base + 10)
        #expect(TestImage.meanBrightness(try #require(EditRenderer.render(image, recipe: darker))) < base - 3)
    }

    @Test func warmthAndTintGoTheWayPhotosDoes() throws {
        let grey = TestImage.quadrant()
        var warm = EditRecipe()
        warm[.warmth] = 0.8
        var magenta = EditRecipe()
        magenta[.tint] = 0.8
        let w = TestImage.color(try #require(EditRenderer.render(grey, recipe: warm)), x: 0.75, y: 0.75)
        #expect(w.r > w.b + 10)
        let m = TestImage.color(try #require(EditRenderer.render(grey, recipe: magenta)), x: 0.75, y: 0.75)
        #expect(m.r > m.g + 5 && m.b > m.g + 5)
    }

    @Test func monoFiltersRemoveColourAndIntensityBlends() throws {
        let image = TestImage.quadrant()
        for filter in [EditFilter.mono, .noir, .silvertone] {
            var recipe = EditRecipe()
            recipe.filter = filter
            let c = TestImage.color(try #require(EditRenderer.render(image, recipe: recipe)), x: 0.25, y: 0.25)
            #expect(abs(c.r - c.g) < 12 && abs(c.g - c.b) < 12, "\(filter)")
        }
        var half = EditRecipe()
        half.filter = .mono
        half.filterIntensity = 0.5
        let c = TestImage.color(try #require(EditRenderer.render(image, recipe: half)), x: 0.25, y: 0.25)
        #expect(c.r > c.g + 30) // still reddish
    }

    @Test func everyFilterAndAdjustmentRenders() throws {
        let image = TestImage.gradient()
        for filter in EditFilter.allCases {
            var recipe = EditRecipe()
            recipe.filter = filter
            let output = try #require(EditRenderer.render(image, recipe: recipe), "\(filter)")
            #expect(output.width == image.width && output.height == image.height)
        }
        for adjustment in EditAdjustment.allCases {
            for value in [adjustment.range.lowerBound, adjustment.range.upperBound] where value != 0 {
                var recipe = EditRecipe()
                recipe[adjustment] = value
                let output = try #require(EditRenderer.render(image, recipe: recipe), "\(adjustment)")
                #expect(output.width == image.width && output.height == image.height)
            }
        }
    }

    @Test func autoEnhancementIsFrozenAndReplayable() throws {
        let image = TestImage.gradient()
        let auto = EditRenderer.autoEnhancement(for: image)
        var recipe = EditRecipe()
        recipe.auto = auto
        let first = try #require(EditRenderer.render(image, recipe: recipe))
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        let second = try #require(EditRenderer.render(image, recipe: decoded))
        #expect(TestImage.pixels(first) == TestImage.pixels(second))
    }

    @Test func quarterTurnIsCounterClockwiseAndFlipMirrors() throws {
        let image = TestImage.quadrant(width: 80, height: 60)
        var turned = EditRecipe()
        turned.quarterTurns = 1
        let left = try #require(EditRenderer.render(image, recipe: turned))
        #expect(left.width == 60 && left.height == 80)
        #expect(TestImage.isRed(left, x: 0.25, y: 0.75)) // top-left went to bottom-left
        #expect(!TestImage.isRed(left, x: 0.25, y: 0.25))

        var flipped = EditRecipe()
        flipped.isFlipped = true
        let mirrored = try #require(EditRenderer.render(image, recipe: flipped))
        #expect(TestImage.isRed(mirrored, x: 0.75, y: 0.25))
        #expect(!TestImage.isRed(mirrored, x: 0.25, y: 0.25))
    }

    @Test func cropKeepsTheChosenPartAtTheRightSize() throws {
        let image = TestImage.quadrant(width: 80, height: 60)
        var recipe = EditRecipe()
        recipe.crop = EditCropRect(x: 0, y: 0, width: 0.5, height: 0.5)
        let cropped = try #require(EditRenderer.render(image, recipe: recipe))
        #expect(cropped.width == 40 && cropped.height == 30)
        #expect(TestImage.isRed(cropped, x: 0.5, y: 0.5))
        #expect(EditGeometry.outputSize(source: CGSize(width: 80, height: 60), recipe: recipe) == CGSize(width: 40, height: 30))

        var straightened = EditRecipe()
        straightened.straighten = 10
        let output = try #require(EditRenderer.render(image, recipe: straightened))
        #expect(output.width == 80 && output.height == 60)
        // The frame stays filled: corners are opaque image, not transparent.
        let corner = TestImage.color(output, x: 0.99, y: 0.99)
        #expect(corner.r > 60 && corner.g > 60)
    }
}

// MARK: - Geometry

struct EditGeometryTests {
    @Test func fourLeftTurnsAndTwoFlipsAreIdentity() {
        let rect = EditCropRect(x: 0.1, y: 0.2, width: 0.3, height: 0.5)
        var turned = rect
        for _ in 0..<4 { turned = EditGeometry.rotatedLeft(turned) }
        #expect(abs(turned.x - rect.x) < 1e-9 && abs(turned.y - rect.y) < 1e-9)
        let twice = EditGeometry.flipped(EditGeometry.flipped(rect))
        #expect(abs(twice.x - rect.x) < 1e-9 && twice.width == rect.width)
        let once = EditGeometry.rotatedLeft(rect)
        #expect(abs(once.width - rect.height) < 1e-9 && abs(once.height - rect.width) < 1e-9)
    }

    @Test func straightenScaleCoversTheFrame() {
        #expect(EditGeometry.straightenScale(canvas: CGSize(width: 4, height: 3), degrees: 0) == 1)
        let scale = EditGeometry.straightenScale(canvas: CGSize(width: 4, height: 3), degrees: 10)
        #expect(scale > 1.2 && scale < 1.3)
        #expect(EditGeometry.straightenScale(canvas: CGSize(width: 4, height: 3), degrees: -10) == scale)
    }

    @Test func freeformDragMovesOnlyTheDraggedCornerAndStaysInside() {
        let start = EditCropRect.full
        let dragged = EditGeometry.drag(start, handle: .topLeading, by: CGSize(width: 0.2, height: 0.1), unitRatio: nil)
        #expect(abs(dragged.x - 0.2) < 1e-9 && abs(dragged.y - 0.1) < 1e-9)
        #expect(abs(dragged.maxX - 1) < 1e-9 && abs(dragged.maxY - 1) < 1e-9)
        let outside = EditGeometry.drag(start, handle: .bottomTrailing, by: CGSize(width: 0.5, height: 0.5), unitRatio: nil)
        #expect(outside == start)
        let tiny = EditGeometry.drag(start, handle: .trailing, by: CGSize(width: -2, height: 0), unitRatio: nil)
        #expect(tiny.width >= 0.06 - 1e-9)
    }

    @Test func lockedDragKeepsRatioAndOppositeCorner() {
        let start = EditCropRect.full
        let ratio = 1.0
        let dragged = EditGeometry.drag(start, handle: .bottomTrailing, by: CGSize(width: -0.3, height: -0.1), unitRatio: ratio)
        #expect(abs(dragged.width / dragged.height - ratio) < 1e-9)
        #expect(dragged.x == 0 && dragged.y == 0)
        let edge = EditGeometry.drag(EditCropRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4), handle: .top,
                                     by: CGSize(width: 0, height: -0.5), unitRatio: ratio)
        #expect(abs(edge.width / edge.height - ratio) < 1e-9)
        #expect(edge.minX >= -1e-9 && edge.maxX <= 1 + 1e-9 && edge.minY >= -1e-9)
        let moved = EditGeometry.drag(EditCropRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4), handle: .move,
                                      by: CGSize(width: 1, height: -1), unitRatio: ratio)
        #expect(moved == EditCropRect(x: 0.6, y: 0, width: 0.4, height: 0.4))
    }

    @Test func aspectPresetsFitInsideTheCurrentCrop() {
        let canvas = CGSize(width: 4000, height: 3000)
        let square = EditGeometry.unitRatio(pixelRatio: CropAspect.square.pixelRatio(canvas: canvas, portrait: false)!, canvas: canvas)
        let fitted = EditGeometry.fit(unitRatio: square, in: .full)
        #expect(abs(fitted.width * canvas.width - fitted.height * canvas.height) < 1e-6)
        #expect(abs(fitted.height - 1) < 1e-9)
        #expect(CropAspect.freeform.pixelRatio(canvas: canvas, portrait: false) == nil)
        #expect(CropAspect.wide16x9.pixelRatio(canvas: canvas, portrait: true)! < 1)
    }

    @Test func lightCurveIsIdentityAtZero() {
        let curve = LightCurve(contrast: 0, brightness: 0, blackPoint: 0, highlightLift: 0)
        #expect(curve.isIdentity)
        for x in stride(from: 0.0, through: 1.0, by: 0.1) { #expect(abs(curve.value(at: x) - x) < 1e-12) }
        let contrast = LightCurve(contrast: 1, brightness: 0, blackPoint: 0, highlightLift: 0)
        #expect(contrast.value(at: 0.25) < 0.25 && contrast.value(at: 0.75) > 0.75)
        #expect(contrast.value(at: 0) == 0 && contrast.value(at: 1) == 1)
    }
}

// MARK: - Switching adjustments off

struct EditToggleTests {
    @Test func aSwitchedOffAdjustmentKeepsItsValueButDoesNotRender() throws {
        let image = TestImage.gradient()
        var recipe = EditRecipe()
        recipe[.exposure] = 0.71
        let on = try #require(EditRenderer.render(image, recipe: recipe))

        recipe.toggleEnabled(.exposure)
        #expect(!recipe.isEnabled(.exposure))
        #expect(recipe[.exposure] == 0.71)
        #expect(recipe.effective(.exposure) == 0)
        #expect(!recipe.hasColorChanges)
        #expect(recipe.isIdentity)
        #expect(!recipe.isEmpty) // kept, so it can be switched back on
        let off = try #require(EditRenderer.render(image, recipe: recipe))
        #expect(TestImage.pixels(off) == TestImage.pixels(image))

        recipe.toggleEnabled(.exposure)
        #expect(recipe.isEnabled(.exposure))
        let again = try #require(EditRenderer.render(image, recipe: recipe))
        #expect(TestImage.pixels(again) == TestImage.pixels(on))
    }

    @Test func onlySetAdjustmentsSwitchOffAndZeroForgetsTheFlag() {
        var recipe = EditRecipe()
        recipe.toggleEnabled(.contrast)
        #expect(recipe.isEnabled(.contrast)) // nothing to switch off at 0
        recipe[.contrast] = 0.3
        recipe.toggleEnabled(.contrast)
        #expect(!recipe.isEnabled(.contrast))
        recipe[.contrast] = 0
        #expect(recipe.isEnabled(.contrast))
        #expect(recipe.isEmpty)
    }

    @Test func autoSwitchedOffKeepsItsStrength() throws {
        let image = TestImage.gradient()
        var recipe = EditRecipe()
        recipe.auto = EditRenderer.autoEnhancement(for: image)
        recipe.autoIntensity = 0.6
        recipe.autoDisabled = true
        #expect(!recipe.isAutoActive)
        #expect(!recipe.isEmpty)
        let off = try #require(EditRenderer.render(image, recipe: recipe))
        #expect(TestImage.pixels(off) == TestImage.pixels(image))
        recipe.autoDisabled = false
        #expect(recipe.isAutoActive)
        #expect(recipe.autoIntensity == 0.6)
    }

    @Test func offFlagsRoundTripAndTheStoreKeepsThem() async throws {
        var recipe = sampleRecipe()
        recipe.toggleEnabled(.warmth)
        recipe.toggleEnabled(.exposure)
        recipe.autoDisabled = true
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(decoded == recipe)
        #expect(decoded.disabledAdjustments == [.warmth, .exposure])
        #expect(decoded.digest == recipe.digest)

        // Done with everything switched off still saves the recipe (Photos keeps it, off).
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = EditStore(directory: fixture.storage.appending(path: "Edits"))
        var allOff = EditRecipe()
        allOff[.exposure] = 0.71
        allOff.toggleEnabled(.exposure)
        let item = makeItem()
        store.save(allOff, for: item)
        #expect(store.recipe(for: item) == allOff)
    }

    @Test func recipesStoredBeforeTheseFieldsDecodeAndKeepTheirFingerprint() throws {
        // As the first editor version wrote it (sorted keys, no off flags, no trim).
        let old = #"{"adjustments":{"exposure":0.4},"autoIntensity":1,"cropAspect":"freeform","cropPortrait":false,"filter":"vivid","filterIntensity":1,"isFlipped":false,"quarterTurns":0,"straighten":0,"version":1}"#
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: Data(old.utf8))
        #expect(decoded[.exposure] == 0.4)
        #expect(decoded.isEnabled(.exposure))
        #expect(!decoded.autoDisabled)
        #expect(decoded.trim == nil)
        #expect(decoded.filter == .vivid)
        // Re-encoded, it is byte for byte what was stored, so cached thumbnails stay valid.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(decoded), as: UTF8.self) == old)

        // Unknown adjustment names from a later version are skipped, not fatal.
        let future = try JSONDecoder().decode(EditRecipe.self, from: Data(#"{"disabledAdjustments":["exposure","someday"],"adjustments":{"exposure":0.2}}"#.utf8))
        #expect(future.disabledAdjustments == [.exposure])
    }
}

// MARK: - Undo history

struct EditHistoryTests {
    @Test func eachChangeIsAStepAndRedoFollowsUndo() {
        var history = EditHistory<Int>()
        #expect(!history.canUndo && !history.canRedo)
        history.didChange(from: 0, to: 1)
        history.didChange(from: 1, to: 2)
        history.didChange(from: 2, to: 2) // no change, no step
        #expect(history.undoStack == [0, 1])

        #expect(history.undo(from: 2) == 1)
        #expect(history.canRedo)
        #expect(history.undo(from: 1) == 0)
        #expect(history.undo(from: 0) == nil)
        #expect(history.redo(from: 0) == 1)
        #expect(history.redo(from: 1) == 2)
        #expect(history.redo(from: 2) == nil)
    }

    @Test func aDragIsOneStep() {
        var history = EditHistory<Double>()
        history.beginGroup(0)
        for tick in 1...40 { history.didChange(from: Double(tick - 1) / 100, to: Double(tick) / 100) }
        history.endGroup(0.4)
        #expect(history.undoStack == [0])
        #expect(history.undo(from: 0.4) == 0)

        // A drag that ends where it began leaves no step.
        var unchanged = EditHistory<Double>()
        unchanged.beginGroup(0.2)
        unchanged.didChange(from: 0.2, to: 0.5)
        unchanged.endGroup(0.2)
        #expect(!unchanged.canUndo)
    }

    @Test func nestedGroupsMakeOneStepAndUndoClosesAnOpenGroup() {
        var history = EditHistory<Int>()
        history.beginGroup(0)
        history.beginGroup(1)
        history.endGroup(2)
        #expect(!history.canUndo) // still inside the outer group
        history.endGroup(3)
        #expect(history.undoStack == [0])

        history.beginGroup(3)
        #expect(history.undo(from: 5) == 3) // the unfinished drag is undone as a whole
        history.endGroup(3) // its late end changes nothing
        #expect(history.undoStack == [0])
    }

    @Test func aNewChangeClearsRedo() {
        var history = EditHistory<Int>()
        history.didChange(from: 0, to: 1)
        _ = history.undo(from: 1)
        #expect(history.canRedo)
        history.didChange(from: 0, to: 7)
        #expect(!history.canRedo)
        #expect(history.undo(from: 7) == 0)
    }

    @Test func historyIsBounded() {
        var history = EditHistory<Int>(limit: 3)
        for value in 0..<10 { history.didChange(from: value, to: value + 1) }
        #expect(history.undoStack == [7, 8, 9])
        history.clear()
        #expect(!history.canUndo && !history.canRedo)
    }
}

// MARK: - Trim

struct VideoTrimTests {
    @Test func clampingKeepsTheTrimInsideTheClip() {
        #expect(VideoTrim(start: -3, end: 50).clamped(toDuration: 10) == VideoTrim(start: 0, end: 10))
        #expect(VideoTrim(start: 4, end: 4.1).clamped(toDuration: 10) == VideoTrim(start: 4, end: 4.5))
        #expect(VideoTrim(start: 9.9, end: 10).clamped(toDuration: 10) == VideoTrim(start: 9.5, end: 10))
        #expect(VideoTrim(start: 7, end: 2).clamped(toDuration: 10) == VideoTrim(start: 7, end: 7.5))
        // A clip shorter than the minimum keeps its whole length.
        #expect(VideoTrim(start: 0.1, end: 0.2).clamped(toDuration: 0.3) == VideoTrim(start: 0, end: 0.3))
        #expect(VideoTrim(start: .nan, end: .infinity).clamped(toDuration: 5) == VideoTrim(start: 0, end: 5))
    }

    @Test func fullTrimAndLength() {
        #expect(VideoTrim.full(8).isFull(duration: 8))
        #expect(!VideoTrim(start: 0.5, end: 8).isFull(duration: 8))
        #expect(VideoTrim(start: 1.5, end: 4).length == 2.5)
    }

    @Test func aTrimAloneIsWorthKeepingButRendersNothing() throws {
        var recipe = EditRecipe()
        recipe.trim = VideoTrim(start: 1, end: 3)
        #expect(!recipe.isEmpty)
        #expect(recipe.isIdentity)
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(decoded.trim == VideoTrim(start: 1, end: 3))
    }
}

// MARK: - Editor undo

@MainActor
struct EditorModelUndoTests {
    @Test func aDragATapToggleAndAFilterAreOneStepEach() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = EditorModel(item: makeItem(), store: EditStore(directory: fixture.storage.appending(path: "Edits")))
        let exposure = EditorTool.adjustment(.exposure)
        #expect(!model.canUndo)

        model.beginChange()
        for tick in 1...71 { model.setValue(Double(tick) / 100, for: exposure) }
        model.endChange()
        #expect(model.history.undoStack.count == 1)

        model.toggle(exposure)
        #expect(model.isOff(exposure))
        #expect(model.value(of: exposure) == 0.71)

        model.selectFilter(.mono)
        #expect(model.history.undoStack.count == 3)

        model.undo()
        #expect(model.recipe.filter == .original)
        model.undo() // Exposure back on, at the same value
        #expect(!model.isOff(exposure))
        #expect(model.value(of: exposure) == 0.71)
        model.undo()
        #expect(model.value(of: exposure) == 0)
        #expect(!model.canUndo)
        #expect(!model.hasChanges)

        model.redo()
        model.redo()
        #expect(model.isOff(exposure))
        model.rotateLeft() // a new step: Redo is gone
        #expect(!model.canRedo)
        model.undo()
        #expect(model.recipe.quarterTurns == 0)
    }
}

// MARK: - Video edits

struct VideoRecipeTests {
    @Test func muteIsKeptOnlyWhenSetAndAloneIsWorthKeeping() throws {
        var recipe = EditRecipe()
        let plain = String(decoding: try JSONEncoder().encode(recipe), as: UTF8.self)
        #expect(!plain.contains("muted"))
        recipe.isMuted = true
        #expect(!recipe.isEmpty)
        #expect(recipe.isIdentity) // the picture is unchanged
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(decoded.isMuted)
    }

    @Test func thePictureRecipeLeavesOutTrimAndMute() {
        var recipe = EditRecipe()
        recipe.trim = VideoTrim(start: 1, end: 2)
        recipe.isMuted = true
        #expect(!VideoEditRendering.changesPicture(VideoEditRendering.pictureRecipe(recipe)))
        recipe.filter = .mono
        let picture = VideoEditRendering.pictureRecipe(recipe)
        #expect(VideoEditRendering.changesPicture(picture))
        #expect(picture.trim == nil && !picture.isMuted)
    }
}

@MainActor
struct VideoEditorModelTests {
    @Test func muteAndPictureEditsShareOneUndoHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let video = MediaItem(sourceID: UUID(), relativePath: "clip.mov", kind: .video, fileSize: 10,
                              date: .distantPast, modificationDate: .distantPast, duration: 4)
        let model = VideoEditorModel(item: video, store: EditStore(directory: fixture.storage.appending(path: "Edits")))
        model.toggleMute()
        #expect(model.isMuted)
        model.editor.selectFilter(.noir)
        #expect(model.hasChanges)
        model.undo()
        #expect(model.recipe.filter == .original)
        model.undo()
        #expect(!model.isMuted)
        #expect(!model.canUndo)
        model.redo()
        #expect(model.isMuted)

        model.tab = .crop
        #expect(model.editor.mode == .crop)
        model.tab = .filters
        #expect(model.editor.mode == .filters)
    }
}

/// The editor shows one uncropped image in every mode, scaled and clipped to the crop
/// outside Crop, so changing mode only moves it.
@MainActor
struct EditorCanvasLayoutTests {
    private let container = CGRect(x: 0, y: 0, width: 400, height: 600)

    @Test func outsideCropTheCropFillsTheAreaAndTheImageLinesUpWithIt() {
        let crop = EditCropRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
        let layout = EditorCanvasLayout(imageSize: CGSize(width: 800, height: 600), crop: crop,
                                        in: container, insets: EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0))
        // The crop is 400 × 150 pixels: 400 points wide, centred.
        #expect(layout.cropRect == CGRect(x: 0, y: 225, width: 400, height: 150))
        #expect(layout.visibleRect == layout.cropRect)
        #expect(layout.imageRect == CGRect(x: -200, y: -75, width: 800, height: 600))
    }

    /// While a handle is dragged the image stays fitted to the crop the drag began with,
    /// the box follows the new crop, and all of the image shows.
    @Test func whileDraggingTheImageHoldsStillAndShowsWhole() {
        let start = EditCropRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
        let dragged = EditCropRect(x: 0.25, y: 0.5, width: 0.25, height: 0.25)
        let insets = EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 0)
        let atStart = EditorCanvasLayout(imageSize: CGSize(width: 800, height: 600), crop: start,
                                         in: container, insets: insets)
        let layout = EditorCanvasLayout(imageSize: CGSize(width: 800, height: 600), crop: dragged, fitting: start,
                                        revealsWhole: true, in: container, insets: insets)
        #expect(layout.imageRect == atStart.imageRect)
        #expect(layout.cropRect == CGRect(x: 0, y: 225, width: 200, height: 150))
        #expect(layout.visibleRect == layout.imageRect)
        // Settled: the smaller crop is zoomed to fill the area.
        let settled = EditorCanvasLayout(imageSize: CGSize(width: 800, height: 600), crop: dragged,
                                         in: container, insets: insets)
        #expect(settled.cropRect == CGRect(x: 0, y: 150, width: 400, height: 300))
    }

    /// Starting a drag anchors the canvas to the current crop: nothing moves, the rest
    /// of the image only becomes visible.
    @Test func startingADragDoesNotMoveTheCanvas() {
        let crop = EditCropRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5)
        let insets = EdgeInsets(top: 72, leading: 28, bottom: 24, trailing: 28)
        let rest = EditorCanvasLayout(imageSize: CGSize(width: 4000, height: 3000), crop: crop,
                                      in: container, insets: insets)
        let anchored = EditorCanvasLayout(imageSize: CGSize(width: 4000, height: 3000), crop: crop, fitting: crop,
                                          revealsWhole: true, in: container, insets: insets)
        #expect(anchored.imageRect == rest.imageRect)
        #expect(abs(anchored.cropRect.minX - rest.cropRect.minX) < 1e-9)
        #expect(abs(anchored.cropRect.width - rest.cropRect.width) < 1e-9)
        #expect(anchored.visibleRect == rest.imageRect)
        #expect(rest.visibleRect == rest.cropRect)
    }

    @Test func aDragStaysInsideTheArea() {
        // The image is twice the area's width, so only its middle half is in the area.
        let bounds = EditorCanvasLayout.unitBounds(of: CGRect(x: -100, y: 0, width: 400, height: 300),
                                                   in: CGRect(x: 0, y: 0, width: 200, height: 300))
        #expect(bounds == EditCropRect(x: 0.25, y: 0, width: 0.5, height: 1))
        let start = EditCropRect(x: 0.3, y: 0.2, width: 0.4, height: 0.6)
        let out = CropOverlay.clamp(CGSize(width: 0.5, height: 0), of: start, handle: .trailing, to: bounds)
        #expect(abs(out.width - 0.05) < 1e-9)
        let moved = CropOverlay.clamp(CGSize(width: -0.5, height: 0.5), of: start, handle: .move, to: bounds)
        #expect(abs(moved.width + 0.05) < 1e-9 && abs(moved.height - 0.2) < 1e-9)
    }

    @Test func changingOnlyTheCropKeepsTheCanvasAndShowsTheNewCrop() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = EditorModel(item: makeItem(), store: EditStore(directory: fixture.storage.appending(path: "Edits")))
        await model.load(frame: TestImage.quadrant())
        while model.preview == nil { try await Task.sleep(for: .milliseconds(10)) }
        let canvas = model.preview
        model.recipe.crop = EditCropRect(x: 0, y: 0, width: 0.5, height: 0.5)
        #expect(model.preview === canvas)
        #expect(model.displayed?.crop == EditCropRect(x: 0, y: 0, width: 0.5, height: 0.5))
        model.mode = .crop
        #expect(model.preview === canvas)
    }
}

/// The filter strip's room and taper, worked out from the scaled sizes.
@MainActor
struct FilterStripLayoutTests {
    private let control = Metrics.Editor.Scaled.control
    private let mark = Metrics.Editor.Scaled.mark

    @Test(arguments: [1.0, 2.0, 3.5])
    func stripLeavesRoomForThePickedTilesRimShadowAndDot(textScale: CGFloat) {
        let control = control * textScale, mark = mark * textScale
        // A shadow fades out over about twice its radius.
        let rim = EditorMetrics.rim(mark: mark)
        let raised = control + 2 * (rim + 2 * rim)
        #expect(EditorMetrics.row(control: control, mark: mark) >= raised)
        #expect(EditorMetrics.overhang(mark: mark) >= EditorOriginalDot.reach(mark: mark))
    }

    @Test func tilesNarrowAwayFromTheMiddleWithoutOverlapping() {
        let pitch = Double(control)
        let places = (0...4).map { EditorStripTaper.place(distance: Double($0)) }
        // The middle tile and its neighbours keep their size; further out they narrow.
        #expect(places[0].scale == 1 && places[1].scale == 1)
        for k in 2..<places.count { #expect(places[k].scale < places[k - 1].scale) }
        // Edge to edge between the middle and its neighbour, then a sliver apart.
        func edges(_ k: Int) -> (near: Double, far: Double) {
            (places[k].distance * pitch - places[k].scale * pitch / 2, places[k].distance * pitch + places[k].scale * pitch / 2)
        }
        #expect(abs(edges(1).near - edges(0).far) < 0.01)
        for k in 2..<places.count {
            let gap = edges(k).near - edges(k - 1).far
            #expect(gap > 0 && gap < pitch / 10)
        }
    }

    @Test func taperIsSymmetricAndKeepsTilesInOrder() {
        var previous = -Double.infinity
        for step in stride(from: -8.0, through: 8.0, by: 0.25) {
            let place = EditorStripTaper.place(distance: step)
            let mirror = EditorStripTaper.place(distance: -step)
            #expect(abs(place.distance + mirror.distance) < 1e-9)
            #expect(place.scale == mirror.scale && place.opacity == mirror.opacity)
            #expect(place.distance > previous)
            previous = place.distance
        }
        #expect(EditorStripTaper.place(distance: 0) == .init(distance: 0, scale: 1, opacity: 1))
        #expect(EditorStripTaper.place(distance: 6).opacity == 0)
    }

    @Test func theFadeReachesPastEveryTileThatShows() {
        let shown = (0...8).map { EditorStripTaper.place(distance: Double($0)) }.filter { $0.opacity > 0 }
        let outermost = shown.map { $0.distance + $0.scale / 2 }.max() ?? 0
        #expect(EditorStripTaper.reach >= outermost - 1e-9)
        #expect(EditorStripTaper.reach > 1)
    }
}

/// The crop box's marks sit just outside the box, so they never cover the picture.
struct CropMarksTests {
    private let thickness = Metrics.Editor.Scaled.mark
    private let length = Metrics.Editor.Gesture.handleGrab / 2

    @Test(arguments: [
        CGRect(x: 40, y: 60, width: 300, height: 200),
        CGRect(x: 0, y: 0, width: 50, height: 30),
        CGRect(x: 10, y: 10, width: 12, height: 400),
    ])
    func marksLieOutsideTheBoxAndTouchIt(box: CGRect) {
        let path = CropMarks(rect: box, thickness: thickness, length: length).path(in: .zero)
        let bounds = path.boundingRect
        // They touch the box all round, and reach out exactly their thickness.
        let t = thickness
        #expect(bounds == box.insetBy(dx: -t, dy: -t))
        // No point of the box's inside is covered, sampled on a grid including its edges.
        var covered = 0
        for i in 0...20 {
            for j in 0...20 {
                let point = CGPoint(x: box.minX + 0.01 + (box.width - 0.02) * CGFloat(i) / 20,
                                    y: box.minY + 0.01 + (box.height - 0.02) * CGFloat(j) / 20)
                if path.contains(point) { covered += 1 }
            }
        }
        #expect(covered == 0)
        // Just outside each corner and each side's middle there is a mark.
        for point in [CGPoint(x: box.minX - 1, y: box.minY - 1), CGPoint(x: box.maxX + 1, y: box.maxY + 1),
                      CGPoint(x: box.minX - 1, y: box.minY + 1), CGPoint(x: box.maxX - 1, y: box.minY - 1)] {
            #expect(path.contains(point))
        }
    }

    @Test func aLargeBoxHasCornerArmsAndMidEdgeMarksOfTheirLength() {
        let box = CGRect(x: 100, y: 100, width: 400, height: 300)
        let path = CropMarks(rect: box, thickness: thickness, length: length).path(in: .zero)
        let t = thickness
        // Corner arm: `length` from the outer corner, not beyond.
        #expect(path.contains(CGPoint(x: box.minX - t + length - 0.5, y: box.minY - 1)))
        #expect(!path.contains(CGPoint(x: box.minX - t + length + 0.5, y: box.minY - 1)))
        // Middle of the top and left sides.
        #expect(path.contains(CGPoint(x: box.midX + length / 2 - 0.5, y: box.minY - 1)))
        #expect(!path.contains(CGPoint(x: box.midX + length / 2 + 0.5, y: box.minY - 1)))
        #expect(path.contains(CGPoint(x: box.minX - 1, y: box.midY)))
        // Nothing between the corner and the middle.
        #expect(!path.contains(CGPoint(x: box.minX + 100, y: box.minY - 1)))
    }
}

/// Where the picture goes, in relation to its area: no measured positions.
@MainActor
struct EditorLayoutTests {
    private let areas = [CGRect(x: 0, y: 0, width: 402, height: 560), CGRect(x: 0, y: 0, width: 834, height: 1100),
                         CGRect(x: 0, y: 0, width: 1210, height: 760)]
    private let sizes = [CGSize(width: 1080, height: 1920), CGSize(width: 3000, height: 2000), CGSize(width: 1000, height: 1000)]

    private func layout(_ size: CGSize, cropping: Bool, in area: CGRect) -> EditorCanvasLayout {
        EditorCanvasLayout(imageSize: size, crop: .full, revealsWhole: cropping, in: area,
                           insets: cropping ? EditorLayout.cropInsets : EditorLayout.insets)
    }

    @Test func outsideCropThePictureFillsItsAreaCentred() {
        for area in areas {
            for size in sizes {
                let rect = layout(size, cropping: false, in: area).cropRect
                #expect(abs(rect.midX - area.midX) < 0.5 && abs(rect.midY - area.midY) < 0.5)
                // It touches the area's sides or its top and bottom.
                #expect(abs(rect.width - area.width) < 0.5 || abs(rect.height - area.height) < 0.5)
            }
        }
    }

    @Test func cropLeavesHalfAGrabAroundThePictureForTheHandles() {
        let half = Metrics.Editor.Gesture.handleGrab / 2
        for area in areas {
            for size in sizes {
                let normal = layout(size, cropping: false, in: area).cropRect
                let crop = layout(size, cropping: true, in: area).imageRect
                #expect(crop.width < normal.width && crop.height < normal.height)
                #expect(abs(crop.midX - normal.midX) < 0.5 && abs(crop.midY - normal.midY) < 0.5)
                #expect(crop.minX >= half - 0.5 && crop.minY >= half - 0.5)
                #expect(crop.maxX <= area.maxX - half + 0.5 && crop.maxY <= area.maxY - half + 0.5)
            }
        }
    }

    @Test func theRulerAndRowGrowWithTheText() {
        let base = EditorMetrics.row(control: Metrics.Editor.Scaled.control, mark: Metrics.Editor.Scaled.mark)
        let larger = EditorMetrics.row(control: 2 * Metrics.Editor.Scaled.control, mark: 2 * Metrics.Editor.Scaled.mark)
        #expect(larger == 2 * base)
        #expect(EditorMetrics.ruler(tick: Metrics.Editor.Scaled.tick) > Metrics.Editor.Scaled.tick)
    }

    @Test func valuesShowAsWholeNumbersOutOfAHundred() {
        #expect(editorDisplayed(0.404) == 40)
        #expect(editorDisplayed(-1) == -100)
        #expect(editorDisplayed(0.004) == 0)
        #expect(editorDisplayed(4.4, scale: 1) == 4)
    }
}

/// Crop's aspect ratios in Photos' order and names.
struct CropAspectOrderTests {
    @Test func aspectsFollowPhotos() throws {
        #expect(CropAspect.allCases.map(\.title)
                == ["Original", "Freeform", "Square", "16:9", "5:4", "7:5", "4:3", "5:3", "3:2"])
        // Recipes saved with the earlier 10:8 name still load as 5:4.
        let decoded = try JSONDecoder().decode(CropAspect.self, from: Data(#""ratio10x8""#.utf8))
        #expect(decoded == .ratio5x4)
    }
}

// MARK: - Mac Adjust groups and the newer adjustments

struct AdjustGroupTests {
    @Test func everyAdjustmentIsInExactlyOneGroupAndTheDialKeepsPhotosSliders() {
        let grouped = EditAdjustment.Group.allCases.flatMap(\.adjustments)
        #expect(Set(grouped) == Set(EditAdjustment.allCases))
        #expect(grouped.count == EditAdjustment.allCases.count)
        // The iPhone and iPad dial shows Photos' sliders only, in their order.
        #expect(EditorTool.all.count == EditAdjustment.dial.count + 1)
        #expect(!EditAdjustment.dial.contains(.light) && !EditAdjustment.dial.contains(.blackAndWhite))
    }

    @Test func newFieldsAreOnlyWrittenWhenSetSoOldRecipesKeepTheirFingerprint() throws {
        var recipe = EditRecipe()
        recipe[.exposure] = 0.4
        let before = recipe.digest
        recipe[.blackAndWhite] = 0.8
        recipe[.vignetteRadius] = -0.3
        #expect(recipe.digest != before)
        recipe[.blackAndWhite] = 0
        recipe[.vignetteRadius] = 0
        #expect(recipe.digest == before)

        recipe[.light] = 0.5
        recipe[.blackAndWhiteGrain] = 0.6
        let decoded = try JSONDecoder().decode(EditRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(decoded == recipe)

        // An adjustment from a later version is skipped; the rest of the recipe still loads.
        let future = try JSONDecoder().decode(EditRecipe.self,
                                              from: Data(#"{"adjustments":{"exposure":0.2,"curves":0.5}}"#.utf8))
        #expect(future[.exposure] == 0.2)
        #expect(future.adjustments.count == 1)
    }

    @Test func summarySlidersMoveTheirOptionsAndStayInRange() {
        var recipe = EditRecipe()
        recipe[.light] = 1
        recipe[.color] = -1
        #expect(recipe.resolved(.exposure) > 0)
        #expect(recipe.resolved(.shadows) > 0)
        #expect(recipe.resolved(.saturation) < 0 && recipe.resolved(.vibrance) < 0)
        recipe[.exposure] = 1
        #expect(recipe.resolved(.exposure) == 1)
        // Switched off, the summary adds nothing.
        recipe.toggleEnabled(.light)
        #expect(recipe.resolved(.shadows) == 0)
    }

    @Test func blackAndWhiteTakesTheColourOutAndTheNewSlidersRender() throws {
        let image = TestImage.quadrant()
        var recipe = EditRecipe()
        recipe[.blackAndWhite] = 1
        let mono = try #require(EditRenderer.render(image, recipe: recipe))
        let red = TestImage.color(mono, x: 0.25, y: 0.25)
        #expect(abs(red.r - red.g) <= 2 && abs(red.g - red.b) <= 2)
        // Neutrals at its top lightens the red quadrant.
        recipe[.blackAndWhiteNeutrals] = 1
        let warm = try #require(EditRenderer.render(image, recipe: recipe))
        #expect(TestImage.color(warm, x: 0.25, y: 0.25).r > red.r + 10)

        for adjustment: EditAdjustment in [.blackAndWhiteTone, .blackAndWhiteGrain, .vignetteRadius, .vignetteSoftness] {
            var each = EditRecipe()
            each[.blackAndWhite] = 1
            each[.vignette] = 0.5
            each[adjustment] = adjustment.range.upperBound
            let output = try #require(EditRenderer.render(image, recipe: each), "\(adjustment)")
            #expect(output.width == image.width && output.height == image.height)
        }
    }

    @Test func autoButtonsMoveTowardsANeutralPicture() {
        let dark = EditRenderer.Statistics(red: 0.2, green: 0.2, blue: 0.2, luminance: 0.2, saturation: 0.1)
        #expect(EditRenderer.autoValues(for: .light, statistics: dark)[.light]! > 0)
        #expect(EditRenderer.autoValues(for: .color, statistics: dark)[.color]! > 0)
        let blue = EditRenderer.Statistics(red: 0.3, green: 0.4, blue: 0.6, luminance: 0.4, saturation: 0.5)
        let balance = EditRenderer.autoValues(for: .whiteBalance, statistics: blue)
        #expect(balance[.warmth]! > 0)
        #expect(EditRenderer.autoValues(for: .vignette, statistics: blue).isEmpty)
        let grey = EditRenderer.statistics(of: TestImage.gradient())
        #expect(grey != nil)
    }
}

@MainActor
struct AdjustGroupModelTests {
    @Test func aGroupSwitchesOffAndOnAsOneStepAndRevertClearsInPlace() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = EditorModel(item: makeItem(), store: EditStore(directory: fixture.storage.appending(path: "Edits")))
        #expect(!model.canToggle(.light))
        model.recipe[.exposure] = 0.3
        model.recipe[.light] = 0.5
        model.toggle(.light)
        #expect(model.isOff(.light))
        #expect(model.recipe.resolved(.exposure) == 0)
        model.undo()
        #expect(!model.isOff(.light))

        #expect(model.hasEdits)
        model.clearEdits()
        #expect(model.recipe == EditRecipe())
        #expect(!model.hasEdits)
        model.undo()
        #expect(model.recipe[.light] == 0.5)
    }
    @Test func aGroupsRevertClearsOnlyThatGroupAsOneStep() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = EditorModel(item: makeItem(), store: EditStore(directory: fixture.storage.appending(path: "Edits")))
        model.recipe[.light] = 0.5
        model.recipe[.exposure] = 0.2
        model.recipe[.warmth] = 0.3
        model.toggle(.light)
        model.revert(.light)
        #expect(!model.canToggle(.light))
        #expect(model.recipe.disabledAdjustments.isEmpty)
        #expect(model.recipe[.warmth] == 0.3)
        model.undo()
        #expect(model.recipe[.exposure] == 0.2 && model.isOff(.light))
    }

    @Test func theViewersPictureStandsInUntilTheEditorHasItsOwn() {
        let picture = TestImage.quadrant()
        let model = EditorModel(item: makeItem(), placeholder: picture, handoffFrame: CGRect(x: 1, y: 2, width: 3, height: 4))
        #expect(model.displayed?.image === picture)
        #expect(model.isAtHandoff)
        #expect(!EditorModel(item: makeItem()).isAtHandoff)
    }
}

/// The iPad column is as wide as its controls whatever the tab's name.
@MainActor
struct EditorColumnWidthTests {
    private func width(name: String) -> Int? {
        let panel = EditorPanel(axis: .vertical) {
            EditorNamePill(title: name)
        } row: {
            Color.clear
        } ruler: {
            Color.clear
        }
        return ImageRenderer(content: panel.frame(height: 300)).cgImage?.width
    }

    @Test func aLongNameDoesNotWidenTheColumn() throws {
        let short = try #require(width(name: "Auto"))
        let long = try #require(width(name: "A name far longer than any control in the column"))
        #expect(short == long)
        #expect(short > 0)
    }
}

#if os(macOS)
/// The Mac sidebar shows values as Photos for Mac does: −1.00…1.00 with two decimals.
struct EditorMacValueTests {
    @Test func valuesHaveTwoDecimalsAndNoNegativeZero() {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
        #expect(EditorMacValue.text(-0.69) == (-0.69).formatted(format))
        #expect(EditorMacValue.text(0.2) == 0.2.formatted(format))
        #expect(EditorMacValue.text(-0.001) == 0.0.formatted(format))
        #expect(EditorMacValue.text(0) == 0.0.formatted(format))
    }
}
#endif

/// The ticks the rulers and the Mac's bar sliders share.
struct EditorTicksTests {
    @Test func ticksCoverTheRangeWithEveryFifthLong() throws {
        let ticks = EditorTicks(range: -1...1, step: 1 / Metrics.Editor.Math.ticksPerUnit)
        let indices = try #require(ticks.indices)
        #expect(indices == -20...20)
        #expect(ticks.value(at: indices.lowerBound) == -1)
        #expect(ticks.isMajor(0) && ticks.isMajor(-5) && !ticks.isMajor(3))
        // Straighten: one per degree.
        #expect(EditorTicks(range: EditRecipe.straightenRange, step: 1).indices?.count == 91)
    }

    @Test func aTickStandsOnTheFarEdge() {
        let horizontal = EditorTicks.rect(at: 10, length: 4, depth: 8, axis: .horizontal)
        #expect(horizontal == CGRect(x: 9.5, y: 4, width: 1, height: 4))
        let vertical = EditorTicks.rect(at: 10, length: 4, depth: 8, axis: .vertical)
        #expect(vertical == CGRect(x: 4, y: 9.5, width: 4, height: 1))
    }
}

/// The Mac's preview strips render the photo across an adjustment's range.
@MainActor
struct EditorPreviewStripTests {
    @Test func previewsFollowTheValuesAndKeepTheRestOfTheRecipe() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let model = EditorModel(item: makeItem(), store: EditStore(directory: fixture.storage.appending(path: "Edits")))
        #expect(await model.previews(of: .light, at: [0]).isEmpty)
        await model.load(frame: TestImage.gradient())
        model.recipe[.light] = 0.5
        let previews = await model.previews(of: .light, at: [-1, 0, 1])
        #expect(previews.count == 3)
        let brightness = previews.map(TestImage.meanBrightness)
        #expect(brightness[0] < brightness[1] && brightness[1] < brightness[2])
        // The strip's renders leave the recipe alone.
        #expect(model.recipe[.light] == 0.5)
    }
}

#if os(macOS)
/// The Mac's crop list names each ratio as it stands: "3:4" in portrait.
struct CropAspectTitleTests {
    @Test func portraitSwapsTheSides() {
        #expect(CropAspect.ratio4x3.title(portrait: true) == "3:4")
        #expect(CropAspect.ratio4x3.title(portrait: false) == "4:3")
        #expect(CropAspect.wide16x9.title(portrait: true) == "9:16")
        #expect(CropAspect.square.title(portrait: true) == CropAspect.square.title)
        #expect(CropAspect.freeform.title(portrait: true) == CropAspect.freeform.title)
    }
}
#endif
