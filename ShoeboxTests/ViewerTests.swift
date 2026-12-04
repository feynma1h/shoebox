import CoreGraphics
import Foundation
import Testing
@testable import Shoebox

struct ViewerMathTests {
    @Test func windowIsClampedToItemRange() {
        #expect(ViewerMath.window(around: 5, count: 100, radius: 2) == 3..<8)
        #expect(ViewerMath.window(around: 0, count: 100, radius: 2) == 0..<3)
        #expect(ViewerMath.window(around: 99, count: 100, radius: 2) == 97..<100)
        #expect(ViewerMath.window(around: 500, count: 3, radius: 1) == 1..<3)
        #expect(ViewerMath.window(around: 0, count: 0, radius: 2).isEmpty)
    }

    @Test func resolvedIndexFollowsSurvivorOrNearest() {
        #expect(ViewerMath.resolvedIndex(previousIndex: 7, indexOfCurrentID: 3, newCount: 10) == 3)
        // Current item removed from the middle: stay at the same slot.
        #expect(ViewerMath.resolvedIndex(previousIndex: 7, indexOfCurrentID: nil, newCount: 10) == 7)
        // Removed from the end: step back to the new last item.
        #expect(ViewerMath.resolvedIndex(previousIndex: 7, indexOfCurrentID: nil, newCount: 4) == 3)
        // Nothing left: close.
        #expect(ViewerMath.resolvedIndex(previousIndex: 7, indexOfCurrentID: nil, newCount: 0) == nil)
    }

    @Test func indexLookupPrefersHintAndFallsBackToScan() {
        let items = (0..<50).map { number in
            MediaItem(sourceID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, relativePath: "f/\(number).jpg",
                      kind: .photo, fileSize: 1, date: .distantPast, modificationDate: .distantPast)
        }
        #expect(ViewerMath.index(of: items[7].id, in: items, near: 7) == 7)
        #expect(ViewerMath.index(of: items[8].id, in: items, near: 7) == 8)
        #expect(ViewerMath.index(of: items[6].id, in: items, near: 7) == 6)
        #expect(ViewerMath.index(of: items[40].id, in: items, near: 7) == 40)
        #expect(ViewerMath.index(of: items[0].id, in: items, near: nil) == 0)
        #expect(ViewerMath.index(of: items[49].id, in: items, near: 49) == 49)
        #expect(ViewerMath.index(of: items[3].id, in: items, near: 900) == 3)
        #expect(ViewerMath.index(of: "missing", in: items, near: 3) == nil)
        #expect(ViewerMath.index(of: "missing", in: [], near: 0) == nil)
    }

    /// Every shape of photo must be wholly visible, whatever the shape of the stage
    /// (wide Mac window, the same window with the inspector open, a portrait phone).
    @Test func fittedSizeNeverExceedsStage() {
        let photos = [CGSize(width: 1920, height: 1080), CGSize(width: 1080, height: 1920), CGSize(width: 3000, height: 1000)]
        let stages = [CGSize(width: 660, height: 372), CGSize(width: 340, height: 372), CGSize(width: 393, height: 852), CGSize(width: 1400, height: 300)]
        for photo in photos {
            for stage in stages {
                let fitted = ViewerMath.fittedSize(content: photo, in: stage)
                #expect(fitted.width <= stage.width + 0.001 && fitted.height <= stage.height + 0.001)
                // Touches the stage on at least one axis, and keeps its shape.
                #expect(abs(fitted.width - stage.width) < 0.001 || abs(fitted.height - stage.height) < 0.001)
                #expect(abs(fitted.width / fitted.height - photo.width / photo.height) < 0.001)
            }
        }
    }

    @Test func fittedSizeKeepsAspect() {
        let landscape = ViewerMath.fittedSize(content: CGSize(width: 4000, height: 3000), in: CGSize(width: 400, height: 800))
        #expect(landscape == CGSize(width: 400, height: 300))
        let portrait = ViewerMath.fittedSize(content: CGSize(width: 3000, height: 4000), in: CGSize(width: 800, height: 400))
        #expect(portrait == CGSize(width: 300, height: 400))
        #expect(ViewerMath.fittedSize(content: .zero, in: CGSize(width: 10, height: 10)) == .zero)
    }

    @Test func decodeTargets() {
        // 4000x3000 photo in a 400x800 pt view at 3x: fitted 400x300 pt → 1200 px.
        #expect(ViewerMath.fitPixelTarget(imageSize: CGSize(width: 4000, height: 3000), viewSize: CGSize(width: 400, height: 800), displayScale: 3) == 1200)
        // Small enough: full size as is.
        #expect(ViewerMath.fullPixelTarget(fullSize: CGSize(width: 4000, height: 3000), maxPixels: 40_000_000) == 4000)
        // Gigantic: scaled so the pixel count stays under the cap.
        let capped = ViewerMath.fullPixelTarget(fullSize: CGSize(width: 20000, height: 10000), maxPixels: 50_000_000)
        #expect(capped == 10000)
        #expect(capped * (capped / 2) <= 50_000_000)
    }

    @Test func decodeTargetHysteresis() {
        // Preview only: decode at the desired size.
        #expect(ViewerMath.decodeTarget(currentLongSide: 0, desiredLongSide: 2000, fullLongSide: nil) == 2000)
        // Never past the file's own size.
        #expect(ViewerMath.decodeTarget(currentLongSide: 0, desiredLongSide: 2000, fullLongSide: 800) == 800)
        #expect(ViewerMath.decodeTarget(currentLongSide: 800, desiredLongSide: 2000, fullLongSide: 800) == nil)
        // Close enough: keep.
        #expect(ViewerMath.decodeTarget(currentLongSide: 1900, desiredLongSide: 2000, fullLongSide: 4000) == nil)
        #expect(ViewerMath.decodeTarget(currentLongSide: 2600, desiredLongSide: 2000, fullLongSide: 4000) == nil)
        // Zoomed in: upgrade.
        #expect(ViewerMath.decodeTarget(currentLongSide: 2000, desiredLongSide: 8000, fullLongSide: 4000) == 4000)
        // Paged away from a full-resolution bitmap: downgrade to release memory.
        #expect(ViewerMath.decodeTarget(currentLongSide: 4000, desiredLongSide: 2000, fullLongSide: 4000) == 2000)
    }

    @Test func zoomLimitsAndDoubleTap() {
        let fitted = CGSize(width: 400, height: 300)
        // 4000 px across 400 pt at 2x → native at 5x, limit 10x.
        #expect(ViewerMath.maximumZoom(fullPixelSize: CGSize(width: 4000, height: 3000), fittedSize: fitted, displayScale: 2) == 10)
        // Tiny images can still be zoomed a bit.
        #expect(ViewerMath.maximumZoom(fullPixelSize: CGSize(width: 200, height: 150), fittedSize: fitted, displayScale: 2) == 4)

        // Same aspect as the container: 2.5x.
        #expect(ViewerMath.doubleTapZoom(fittedSize: fitted, container: fitted, maximum: 10) == 2.5)
        // Panorama in a tall view: zoom until it fills the height.
        let pano = CGSize(width: 400, height: 100)
        #expect(ViewerMath.doubleTapZoom(fittedSize: pano, container: CGSize(width: 400, height: 800), maximum: 20) == 8)
        #expect(ViewerMath.doubleTapZoom(fittedSize: pano, container: CGSize(width: 400, height: 800), maximum: 4) == 4)
    }

    @Test func zoomRectIsCentredOnTap() {
        let rect = ViewerMath.zoomRect(center: CGPoint(x: 100, y: 50), scale: 4, container: CGSize(width: 400, height: 800))
        #expect(rect == CGRect(x: 50, y: -50, width: 100, height: 200))
        #expect(rect.midX == 100)
        #expect(rect.midY == 50)
    }

    @Test func clampedOffsetStaysInScrollableRange() {
        let bounds = CGSize(width: 400, height: 800)
        let content = CGSize(width: 1200, height: 900)
        #expect(ViewerMath.clampedOffset(anchor: CGPoint(x: 0.5, y: 0.5), contentSize: content, bounds: bounds) == CGPoint(x: 400, y: 50))
        #expect(ViewerMath.clampedOffset(anchor: CGPoint(x: 0, y: 0), contentSize: content, bounds: bounds) == .zero)
        #expect(ViewerMath.clampedOffset(anchor: CGPoint(x: 1, y: 1), contentSize: content, bounds: bounds) == CGPoint(x: 800, y: 100))
        // Content smaller than the view cannot scroll.
        #expect(ViewerMath.clampedOffset(anchor: CGPoint(x: 0.9, y: 0.9), contentSize: CGSize(width: 100, height: 100), bounds: bounds) == .zero)
    }

    @Test func dismissThresholds() {
        #expect(ViewerMath.dismissProgress(translationY: -50) == 0)
        #expect(ViewerMath.dismissProgress(translationY: 200) == 0.5)
        #expect(ViewerMath.dismissProgress(translationY: 4000) == 1)
        #expect(ViewerMath.shouldDismiss(translationY: 200, velocityY: 0))
        #expect(ViewerMath.shouldDismiss(translationY: 60, velocityY: 1500))
        #expect(!ViewerMath.shouldDismiss(translationY: 60, velocityY: 100))
        #expect(!ViewerMath.shouldDismiss(translationY: 5, velocityY: 3000))
    }

    @Test func filmstripDragMapsToIndex() {
        // Dragging left by three cells moves three items forward.
        #expect(ViewerMath.filmstripPosition(start: 10, translation: -96, step: 32, count: 100) == 13)
        #expect(ViewerMath.filmstripPosition(start: 10, translation: 100_000, step: 32, count: 100) == 0)
        #expect(ViewerMath.filmstripPosition(start: 10, translation: -100_000, step: 32, count: 100) == 99)
        #expect(ViewerMath.filmstripPosition(start: 0, translation: 10, step: 32, count: 0) == 0)
    }
}

struct ViewerFormatTests {
    @Test func exposureAndDuration() {
        #expect(ViewerFormat.exposure(1.0 / 250) == "1/250 s")
        #expect(ViewerFormat.exposure(0.0333) == "1/30 s")
        #expect(ViewerFormat.exposure(2) == "2 s")
        #expect(ViewerFormat.duration(7) == "0:07")
        #expect(ViewerFormat.duration(754) == "12:34")
        #expect(ViewerFormat.duration(3723) == "1:02:03")
        #expect(ViewerFormat.dimensions(width: 4032, height: 3024) == "4032 × 3024")
    }

    @Test func cameraNameAvoidsRepeatingTheMake() {
        #expect(ViewerFormat.camera(make: "Canon", model: "Canon EOS R5") == "Canon EOS R5")
        #expect(ViewerFormat.camera(make: "Apple", model: "iPhone 17 Pro") == "Apple iPhone 17 Pro")
        #expect(ViewerFormat.camera(make: nil, model: "X100V") == "X100V")
        #expect(ViewerFormat.camera(make: " ", model: nil) == nil)
    }

    @Test func infoSectionsHideEmptyRows() {
        let item = MediaItem(sourceID: UUID(), relativePath: "Trips/Iceland/IMG_1.jpg", kind: .photo, fileSize: 2_000_000, date: .now, modificationDate: .now)
        let bare = ViewerFormat.infoSections(item: item, details: nil, sourceName: nil)
        #expect(bare.map(\.title) == ["Date", "File"])
        #expect(bare.last?.rows.map(\.label) == ["Folder", "Kind", "Size"])
        #expect(bare.last?.rows.first?.value == "Trips/Iceland")

        var details = MediaDetails()
        details.pixelWidth = 6000
        details.pixelHeight = 4000
        details.cameraModel = "X100V"
        details.iso = 400
        details.exposureTime = 1.0 / 500
        details.latitude = 64.1466
        details.longitude = -21.9426
        let full = ViewerFormat.infoSections(item: item, details: details, sourceName: "SD Card")
        #expect(full.map(\.title) == ["Date", "Camera", "Image", "Location", "File"])
        let camera = full[1].rows
        #expect(camera.map(\.label) == ["Camera", "Shutter Speed", "ISO"])
        #expect(camera[1].value == "1/500 s")
        #expect(full[3].rows.first?.value.hasSuffix("W") == true)
        #expect(full[4].rows.first == InfoRow(label: "Drive", value: "SD Card"))

        // Only one of the two coordinates: no location section at all.
        details.longitude = nil
        #expect(!ViewerFormat.infoSections(item: item, details: details, sourceName: nil).contains { $0.title == "Location" })
    }
}

@MainActor
struct ViewerModelTests {
    private func makeItems(_ count: Int, source: UUID = UUID()) -> [MediaItem] {
        (0..<count).map {
            MediaItem(sourceID: source, relativePath: "f/\($0).jpg", kind: .photo, fileSize: 1, date: Date(timeIntervalSince1970: Double($0)), modificationDate: .now)
        }
    }

    @Test func startsOnRequestedItemAndPages() {
        let items = makeItems(10)
        let model = ViewerModel()
        #expect(model.setItems(items, preferredID: items[4].id))
        #expect(model.index == 4)
        model.step(by: 1)
        #expect(model.currentItem?.id == items[5].id)
        model.step(by: 100)
        #expect(model.index == 9)
        #expect(!model.canStepForward)
        model.show(id: items[0].id)
        #expect(model.index == 0)
        #expect(!model.canStepBackward)
    }

    @Test func survivesItemsChangingUnderneath() {
        let items = makeItems(10)
        let model = ViewerModel()
        model.setItems(items, preferredID: items[6].id)

        // Items before the current one disappear: same item, new index.
        #expect(model.setItems(Array(items[3...]), preferredID: items[6].id))
        #expect(model.currentItem?.id == items[6].id)
        #expect(model.index == 3)

        // The current item disappears: nearest neighbour takes its slot.
        var without = Array(items[3...])
        without.remove(at: 3)
        #expect(model.setItems(without, preferredID: items[6].id))
        #expect(model.currentItem?.id == items[7].id)

        // Everything disappears: close.
        #expect(!model.setItems([], preferredID: items[7].id))
    }

    @Test func zoomingHidesChromeAndPagingResetsZoom() {
        let items = makeItems(3)
        let model = ViewerModel()
        model.setItems(items, preferredID: items[0].id)
        #expect(model.chromeVisible)
        model.setZoomed(true)
        #expect(model.isZoomed)
        // iOS goes immersive on zoom; the Mac keeps its filmstrip (it is beside the photo, not over it).
        #if os(iOS)
        #expect(!model.chromeVisible)
        #else
        #expect(model.chromeVisible)
        #endif
        model.step(by: 1)
        #expect(!model.isZoomed)
    }
}
