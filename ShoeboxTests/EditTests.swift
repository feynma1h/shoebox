import CoreGraphics
import CoreImage
import Foundation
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

    @Test func videosAreNeverEdited() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = EditStore(directory: fixture.storage.appending(path: "Edits"))
        let video = MediaItem(sourceID: UUID(), relativePath: "clip.mov", kind: .video, fileSize: 10,
                              date: .distantPast, modificationDate: .distantPast)
        store.save(sampleRecipe(), for: video)
        #expect(store.recipe(for: video) == nil)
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
