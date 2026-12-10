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

    // MARK: Swipe-down dismissal, against values measured in Photos

    @Test func dismissScaleMatchesMeasuredTable() {
        // iPhone, portrait.
        let phone: [(CGFloat, CGFloat)] = [
            (10, 1.000), (20, 0.997), (30, 0.993), (40, 0.990), (50, 0.983), (75, 0.967), (90, 0.957),
            (100, 0.947), (125, 0.924), (140, 0.910), (150, 0.900), (190, 0.864), (200, 0.854),
            (240, 0.819), (250, 0.811), (300, 0.776), (350, 0.748),
        ]
        // iPad, portrait, where the taller screen allows longer drags: no floor at 0.75.
        let pad: [(CGFloat, CGFloat)] = [
            (20, 0.997), (50, 0.985), (100, 0.946), (150, 0.900), (200, 0.853), (250, 0.812),
            (350, 0.748), (450, 0.703), (550, 0.671),
        ]
        for (travel, scale) in phone + pad {
            #expect(abs(ViewerMath.dismissScale(translationY: travel) - scale) < 0.006, "travel \(travel)")
        }
        // Levels off above 0.6; upward travel does not scale.
        #expect(ViewerMath.dismissScale(translationY: 5000) > 0.6)
        #expect(ViewerMath.dismissScale(translationY: 0) == 1)
        #expect(ViewerMath.dismissScale(translationY: -80) == 1)
    }

    @Test func dismissBackgroundMatchesMeasuredTable() {
        let measured: [(CGFloat, CGFloat)] = [
            (40, 0.99), (50, 0.98), (75, 0.94), (90, 0.90), (100, 0.88), (125, 0.81), (140, 0.75),
            (150, 0.72), (190, 0.55), (200, 0.50), (240, 0.34), (250, 0.31), (300, 0.13), (350, 0.05), (395, 0.01),
        ]
        for (travel, opacity) in measured {
            #expect(abs(ViewerMath.dismissBackgroundOpacity(translationY: travel) - opacity) < 0.02, "travel \(travel)")
        }
        #expect(ViewerMath.dismissBackgroundOpacity(translationY: 0) == 1)
        #expect(ViewerMath.dismissBackgroundOpacity(translationY: 15) == 1)
        #expect(ViewerMath.dismissBackgroundOpacity(translationY: -40) == 1)
        #expect(ViewerMath.dismissBackgroundOpacity(translationY: 390) == 0)
    }

    @Test func dismissChromeFadesWithDistance() {
        let measured: [(CGFloat, CGFloat)] = [(0, 1.0), (10, 0.87), (20, 0.76), (30, 0.71), (50, 0.49), (75, 0.29), (100, 0.1)]
        for (travel, opacity) in measured {
            #expect(abs(ViewerMath.dismissBarOpacity(translationY: travel) - opacity) < 0.11, "travel \(travel)")
        }
        #expect(ViewerMath.dismissBarOpacity(translationY: 400) == 0)
        #expect(ViewerMath.dismissBarOpacity(translationY: -30) == 1)
        // iPhone: the filmstrip is still there at 10 pt and gone by 20.
        #expect(ViewerMath.dismissFilmstripOpacity(translationY: 10, fadesWithBars: false) > 0)
        #expect(ViewerMath.dismissFilmstripOpacity(translationY: 20, fadesWithBars: false) == 0)
        #expect(ViewerMath.dismissFilmstripOpacity(translationY: 0, fadesWithBars: false) == 1)
        // iPad: about half at 50 pt, with the toolbar.
        #expect(ViewerMath.dismissFilmstripOpacity(translationY: 50, fadesWithBars: true) == 0.5)
        #expect(ViewerMath.dismissFilmstripOpacity(translationY: 100, fadesWithBars: true) == 0)
    }

    @Test func dismissTrackingIsOneToOneDownAndDampedSideways() {
        #expect(ViewerMath.dismissOffset(translation: CGSize(width: 0, height: 252)).height == 252)
        #expect(ViewerMath.dismissOffset(translation: CGSize(width: 0, height: -40)).height == -40)
        // Media travel measured for sideways finger travel (iPhone and iPad, both orientations).
        let measured: [(CGFloat, CGFloat)] = [(25, 22), (50, 40.7), (100, 69.3), (150, 91.3), (200, 109.3), (200, 110)]
        for (finger, media) in measured {
            #expect(abs(ViewerMath.dismissOffset(translation: CGSize(width: finger, height: 100)).width - media) < 2.5)
            #expect(abs(ViewerMath.dismissOffset(translation: CGSize(width: -finger, height: 100)).width + media) < 2.5)
        }
    }

    @Test func dismissScaleIsAnchoredAtTheFinger() {
        // Measured: a 402-wide photo grabbed 60 pt from its left edge has that edge at
        // x = 6.0 when scaled to 0.900 and at 11.3 when scaled to 0.813. (On an iPad,
        // grabbed 200 pt in: 20.0 at 0.900 and 50.5 at 0.748.)
        let container = CGSize(width: 402, height: 874)
        let media = CGRect(x: 0, y: 324, width: 402, height: 226)
        let grab = CGPoint(x: 60, y: 340)
        let at150 = ViewerMath.dismissDragPose(container: container, grab: grab, translation: CGSize(width: 0, height: 150))
        #expect(abs(at150.apply(to: media, container: container).minX - 6.0) < 0.5)
        let at250 = ViewerMath.dismissDragPose(container: container, grab: grab, translation: CGSize(width: 0, height: 250))
        #expect(abs(at250.apply(to: media, container: container).minX - 11.3) < 0.5)
        let padPose = ViewerMath.dismissDragPose(container: CGSize(width: 820, height: 1180), grab: CGPoint(x: 200, y: 400),
                                                 translation: CGSize(width: 0, height: 350))
        let padMedia = CGRect(x: 0, y: 282, width: 820, height: 615.5)
        #expect(abs(padPose.apply(to: padMedia, container: CGSize(width: 820, height: 1180)).minX - 50.5) < 1)
        // The grabbed point itself moves exactly with the finger.
        let point = at250.apply(to: CGRect(origin: grab, size: .zero), container: container)
        #expect(abs(point.minX - 60) < 0.001)
        #expect(abs(point.minY - 590) < 0.001)
        // Nothing dragged: nothing moves.
        #expect(ViewerMath.dismissDragPose(container: container, grab: grab, translation: .zero) == .rest)
    }

    @Test func releaseFollowsTheLastDirection() {
        func outcome(_ path: [CGFloat]) -> Bool {
            var direction = ViewerMath.DismissDirection()
            for y in path { direction.track(translationY: y) }
            return direction.shouldDismiss
        }
        // Held still after any downward travel, or a short flick: dismiss. No distance threshold.
        #expect(outcome([0, 10, 20]))
        #expect(outcome([0, 5]))
        #expect(outcome([0, 100, 190, 190, 190]))
        // The probes made in Photos.
        #expect(!outcome([0, 100, 200, 190, 180]))            // down 200, up 20
        #expect(!outcome([0, 200, 195]))                      // up 5
        #expect(outcome([0, 240, 239.5]))                     // up 0.5
        #expect(!outcome([0, 200, 180, 183]))                 // up 20, down 3
        #expect(outcome([0, 200, 180, 190]))                  // up 20, down 10
        #expect(!outcome([0, 100, 50, 0, -40]))               // up to 40 above the start
        #expect(outcome([0, 100, 0, -40, -30]))               // ...then down 10: dismisses from above
        // A slow creep back up counts as soon as it adds up.
        #expect(!outcome([0, 100, 99, 98, 97, 96, 95]))
        // A fresh tracker starts downward: one drag's outcome never leaks into the next.
        #expect(ViewerMath.DismissDirection().shouldDismiss)
    }

    @Test func flightMorphsFromFittedMediaToTheSquareCell() {
        let container = CGSize(width: 402, height: 874)
        let media = CGRect(x: 0, y: 324, width: 402, height: 226) // 16:9, fitted
        let cell = CGRect(x: 134.67, y: 385.33, width: 132.67, height: 132.67)
        let start = ViewerMath.dismissDragPose(container: container, grab: CGPoint(x: 201, y: 437),
                                               translation: CGSize(width: 0, height: 200))
        let from = start.apply(to: media, container: container)

        // Leaves from exactly where the drag held it, unclipped.
        let begin = ViewerMath.flight(media: media, visible: media, start: start, cell: cell, container: container, progress: 0)
        #expect(abs(begin.pose.scale - start.scale) < 1e-9)
        #expect(abs(begin.pose.offset.width - start.offset.width) < 1e-9)
        #expect(abs(begin.pose.offset.height - start.offset.height) < 1e-9)
        #expect(begin.clip == from)

        // Lands exactly on the cell, the media aspect-filling it.
        let end = ViewerMath.flight(media: media, visible: media, start: start, cell: cell, container: container, progress: 1)
        #expect(end.clip == cell)
        let landed = end.pose.apply(to: media, container: container)
        #expect(abs(landed.height - cell.height) < 0.001)
        #expect(landed.width > cell.width)
        #expect(abs(landed.midX - cell.midX) < 0.001)
        #expect(abs(landed.midY - cell.midY) < 0.001)

        // On the way the clip moves in a straight line and the media always covers it.
        for progress in stride(from: CGFloat(0), through: 1, by: 0.125) {
            let step = ViewerMath.flight(media: media, visible: media, start: start, cell: cell, container: container, progress: progress)
            let drawn = step.pose.apply(to: media, container: container)
            #expect(drawn.insetBy(dx: -0.001, dy: -0.001).contains(step.clip))
            #expect(abs(step.clip.width - (from.width + (cell.width - from.width) * progress)) < 0.001)
            #expect(abs(step.clip.midY - (from.midY + (cell.midY - from.midY) * progress)) < 0.001)
        }
    }

    @Test func flightCropMatchesMeasuredShapes() {
        // Photos, 16:9 photo: 347x195 -> 327x189 -> 287x177 -> 250x167 -> 133x133.
        let from = CGRect(x: 0, y: 0, width: 347, height: 195), cell = CGRect(x: 0, y: 0, width: 133, height: 133)
        for (width, height) in [(327.0, 189.0), (287.0, 177.0), (250.0, 167.0)] {
            let progress = (347 - width) / (347 - 133)
            #expect(abs(ViewerMath.interpolate(from, cell, progress).height - height) < 1.5)
        }
        // A wide panorama grows in height while its width is cut (343x60 -> 216x87 -> 133x133).
        let pano = CGRect(x: 0, y: 0, width: 343, height: 60)
        let middle = ViewerMath.interpolate(pano, cell, (343.0 - 216) / (343 - 133))
        #expect(abs(middle.height - 87) < 20)
        #expect(middle.height > 60)
        let container = CGSize(width: 402, height: 874)
        let media = CGRect(x: 0, y: 403.5, width: 402, height: 67)
        let pose = ViewerMath.fillPose(media: media, filling: CGRect(x: 100, y: 100, width: 133, height: 133), container: container)
        #expect(abs(pose.apply(to: media, container: container).height - 133) < 0.001)
    }

    @Test func flightVelocityAndTarget() {
        // Leaving at 600 pt/s straight toward a cell 300 pt away: two lengths per second.
        #expect(ViewerMath.flightInitialVelocity(from: CGPoint(x: 0, y: 300), to: .zero, velocity: CGPoint(x: 0, y: -600)) == 2)
        // Moving away from the cell counts against it; sideways motion does not count.
        #expect(ViewerMath.flightInitialVelocity(from: CGPoint(x: 0, y: 300), to: .zero, velocity: CGPoint(x: 0, y: 600)) == -2)
        #expect(ViewerMath.flightInitialVelocity(from: CGPoint(x: 0, y: 300), to: .zero, velocity: CGPoint(x: 500, y: 0)) == 0)
        // Bounded, and safe when already there.
        #expect(ViewerMath.flightInitialVelocity(from: CGPoint(x: 0, y: 10), to: .zero, velocity: CGPoint(x: 0, y: 9000)) == -10)
        #expect(ViewerMath.flightInitialVelocity(from: .zero, to: .zero, velocity: CGPoint(x: 0, y: 900)) == 0)

        let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
        #expect(ViewerMath.isFlightTarget(CGRect(x: 134, y: 385, width: 133, height: 133), in: screen))
        #expect(ViewerMath.isFlightTarget(CGRect(x: 134, y: -40, width: 133, height: 133), in: screen))
        #expect(!ViewerMath.isFlightTarget(CGRect(x: 134, y: -100, width: 133, height: 133), in: screen))
        #expect(!ViewerMath.isFlightTarget(CGRect(x: 134, y: 2000, width: 133, height: 133), in: screen))
        #expect(!ViewerMath.isFlightTarget(.zero, in: screen))
    }

    @Test func infoSwipeThresholds() {
        // Revealing: only upward travel counts.
        #expect(ViewerMath.shouldToggleInfo(translationY: -90, velocityY: 0, revealing: true))
        #expect(ViewerMath.shouldToggleInfo(translationY: -30, velocityY: -900, revealing: true))
        #expect(!ViewerMath.shouldToggleInfo(translationY: -30, velocityY: -100, revealing: true))
        #expect(!ViewerMath.shouldToggleInfo(translationY: -10, velocityY: -2000, revealing: true))
        #expect(!ViewerMath.shouldToggleInfo(translationY: 200, velocityY: 2000, revealing: true))
        // Hiding: only downward travel counts.
        #expect(ViewerMath.shouldToggleInfo(translationY: 90, velocityY: 0, revealing: false))
        #expect(ViewerMath.shouldToggleInfo(translationY: 30, velocityY: 900, revealing: false))
        #expect(!ViewerMath.shouldToggleInfo(translationY: -200, velocityY: -2000, revealing: false))

        // The media follows the pull with resistance, in one direction only, up to a limit.
        #expect(ViewerMath.infoDragOffset(translationY: -100, revealing: true) == -40)
        #expect(ViewerMath.infoDragOffset(translationY: 50, revealing: true) == 0)
        #expect(ViewerMath.infoDragOffset(translationY: -1000, revealing: true) == -80)
        #expect(ViewerMath.infoDragOffset(translationY: 100, revealing: false) == 40)
        #expect(ViewerMath.infoDragOffset(translationY: -50, revealing: false) == 0)
    }

    @Test func stackedInfoProgressFollowsTheFinger() {
        let travel: CGFloat = 500
        // 1:1 both ways: 100 pt up from hidden is a fifth of the way in.
        #expect(ViewerMath.infoProgress(start: 0, translationY: -100, travel: travel) == 0.2)
        #expect(ViewerMath.infoProgress(start: 1, translationY: 250, travel: travel) == 0.5)
        // Clamped at both ends.
        #expect(ViewerMath.infoProgress(start: 0, translationY: 80, travel: travel) == 0)
        #expect(ViewerMath.infoProgress(start: 1, translationY: -80, travel: travel) == 1)
        #expect(ViewerMath.infoTravel(container: CGSize(width: 402, height: 874), mediaHeight: 374) == 500)
        #expect(ViewerMath.infoTravel(container: .zero, mediaHeight: 0) == 1)
    }

    @Test func stackedInfoReleaseSettlesWhereTheDragPoints() {
        let travel: CGFloat = 500
        // Held still: whichever half it is in.
        #expect(!ViewerMath.infoSettlesShown(progress: 0.3, velocityY: 0, travel: travel))
        #expect(ViewerMath.infoSettlesShown(progress: 0.6, velocityY: 0, travel: travel))
        // A short upward flick carries it in; a downward flick past half way takes it back.
        #expect(ViewerMath.infoSettlesShown(progress: 0.06, velocityY: -800, travel: travel))
        #expect(!ViewerMath.infoSettlesShown(progress: 0.8, velocityY: 900, travel: travel))
        // A slow drift does not.
        #expect(!ViewerMath.infoSettlesShown(progress: 0.2, velocityY: -100, travel: travel))
        // Projection: about half a second of the release velocity.
        #expect(abs(ViewerMath.infoProjectedProgress(progress: 0.5, velocityY: -100, travel: travel) - 0.5998) < 0.0001)
    }

    @Test func restingFingerReleasesAtRest() {
        #expect(ViewerMath.releaseVelocity(reported: -520, sinceLastMove: 0.3) == 0)
        #expect(ViewerMath.releaseVelocity(reported: -520, sinceLastMove: 0.016) == -520)
    }

    @Test func stackedInfoSpringCarriesTheFingerVelocity() {
        // 500 pt/s upward over a 500 pt travel is one progress per second; with half the
        // way left that is two "remaining distances" per second.
        #expect(ViewerMath.infoSpringVelocity(progress: 0.5, target: 1, velocityY: -500, travel: 500) == 2)
        // Moving away from the target counts against it.
        #expect(ViewerMath.infoSpringVelocity(progress: 0.5, target: 1, velocityY: 500, travel: 500) == -2)
        #expect(ViewerMath.infoSpringVelocity(progress: 0.5, target: 0, velocityY: 500, travel: 500) == 2)
        // Already there, or a wild flick right next to the end: bounded.
        #expect(ViewerMath.infoSpringVelocity(progress: 1, target: 1, velocityY: -900, travel: 500) == 0)
        #expect(ViewerMath.infoSpringVelocity(progress: 0.99, target: 1, velocityY: -5000, travel: 500) == 30)
    }

    @Test func stackedInfoRevealPose() {
        let container = CGSize(width: 400, height: 800)
        // A 4:3 landscape photo, fitted to the width in the middle of the screen.
        let media = CGRect(x: 0, y: 250, width: 400, height: 300)
        let rest = ViewerMath.infoRevealPose(media: media, container: container, mediaHeight: 360, progress: 0)
        #expect(rest.pose == .rest)
        #expect(rest.clip == CGRect(origin: .zero, size: container))
        // Shown: it fills the 400 x 360 band at the top (cropped at the sides) and is clipped to it.
        let shown = ViewerMath.infoRevealPose(media: media, container: container, mediaHeight: 360, progress: 1)
        let drawn = shown.pose.apply(to: media, container: container)
        #expect(abs(drawn.height - 360) < 0.001)
        #expect(abs(drawn.midX - 200) < 0.001 && abs(drawn.midY - 180) < 0.001)
        #expect(drawn.width >= 400)
        #expect(shown.clip == CGRect(x: 0, y: 0, width: 400, height: 360))
        // The panel's top meets the band.
        #expect(ViewerMath.infoPanelTop(container: container, mediaHeight: 360, progress: 1) == 360)
        #expect(ViewerMath.infoPanelTop(container: container, mediaHeight: 360, progress: 0) == 800)
        #expect(ViewerMath.infoPanelTop(container: container, mediaHeight: 360, progress: 0.5) == 580)
    }

    @Test func infoMediaHeightFollowsAspectWithinLimits() {
        let screen = CGSize(width: 400, height: 800)
        #expect(ViewerMath.infoMediaHeight(container: screen, aspectRatio: 4.0 / 3) == 300)
        #expect(ViewerMath.infoMediaHeight(container: screen, aspectRatio: 3) == 200) // panorama: not thinner than 25%
        #expect(ViewerMath.infoMediaHeight(container: screen, aspectRatio: 9.0 / 16) == 384) // portrait: not taller than 48%
        #expect(ViewerMath.infoMediaHeight(container: screen, aspectRatio: nil) == 320)
        #expect(ViewerMath.infoMediaHeight(container: .zero, aspectRatio: 1) == 0)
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
        #expect(bare.map(\.title) == ["File"])
        #expect(bare.last?.rows.map(\.label) == ["Folder", "Kind", "Modified"])
        #expect(bare.last?.rows.first?.value == "Trips/Iceland")

        var details = MediaDetails()
        details.colorProfile = "Display P3"
        details.latitude = 64.1466
        details.longitude = -21.9426
        let full = ViewerFormat.infoSections(item: item, details: details, sourceName: "SD Card")
        #expect(full.map(\.title) == ["Location", "File"])
        #expect(full[0].rows.first?.value.hasSuffix("W") == true)
        #expect(full[1].rows.first == InfoRow(label: "Drive", value: "SD Card"))
        #expect(full[1].rows.map(\.label) == ["Drive", "Folder", "Kind", "Color Profile", "Modified"])

        // Only one of the two coordinates: no location section at all.
        details.longitude = nil
        #expect(!ViewerFormat.infoSections(item: item, details: details, sourceName: nil).contains { $0.title == "Location" })
    }

    // Fixed calendar / locale so the wording does not depend on the machine running the tests.
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    @Test func titleDateFollowsPhotosWording() {
        let locale = Locale(identifier: "en_GB")
        let now = date(2026, 12, 4, 17, 30) // a Friday
        func title(_ date: Date) -> String {
            ViewerFormat.titleDate(date, relativeTo: now, calendar: calendar, locale: locale)
        }
        #expect(title(date(2026, 12, 4, 0, 5)) == "Today")
        #expect(title(date(2026, 12, 3, 23, 59)) == "Yesterday")
        #expect(title(date(2026, 12, 2, 17, 28)) == "Wednesday")
        #expect(title(date(2026, 11, 28)) == "Saturday") // six days back: still a weekday
        #expect(title(date(2026, 11, 27)) == "27 November") // a week back: day and month
        #expect(title(date(2026, 10, 30)) == "30 October")
        #expect(title(date(2023, 3, 5)) == "5 March 2023")
        #expect(title(date(2025, 12, 31)) == "31 December 2025")
        // A camera clock set in the future gets a plain date, never "Today".
        #expect(title(date(2026, 12, 5)) == "5 December")
        #expect(title(date(2027, 1, 1)) == "1 January 2027")

        #expect(ViewerFormat.titleDate(date(2023, 3, 5), relativeTo: now, calendar: calendar, locale: Locale(identifier: "en_US")) == "March 5, 2023")
        #expect(ViewerFormat.titleTime(date(2026, 10, 30, 8, 59), calendar: calendar, locale: locale) == "08:59")
    }

    @Test func infoSummaryForPhoto() {
        let locale = Locale(identifier: "en_GB")
        let taken = date(2026, 10, 30, 8, 59)
        let item = MediaItem(sourceID: UUID(), relativePath: "DCIM/IMG_0043.jpg", kind: .photo, fileSize: 58_000, date: taken,
                             modificationDate: taken, pixelWidth: 1600, pixelHeight: 1200)
        let bare = ViewerFormat.infoSummary(item: item, details: nil, calendar: calendar, locale: locale)
        #expect(bare.dateLine == "Friday • 30 Oct 2026 • 08:59")
        #expect(bare.filename == "IMG_0043.jpg")
        #expect(bare.camera == nil)
        #expect(bare.lens == nil)
        #expect(bare.badges == ["JPEG"])
        #expect(bare.specs.hasPrefix("1.9 MP • 1600 × 1200 • "))
        #expect(bare.exposure.isEmpty)

        var details = MediaDetails()
        details.cameraMake = "Shoebox"
        details.cameraModel = "SampleCam 1"
        details.lensModel = "Sample Lens 24mm"
        details.iso = 100
        details.focalLength = 24
        details.aperture = 1.8
        details.exposureTime = 1.0 / 120
        details.captureDate = date(2023, 3, 5, 15, 45)
        let full = ViewerFormat.infoSummary(item: item, details: details, calendar: calendar, locale: locale)
        #expect(full.dateLine == "Sunday • 5 Mar 2023 • 15:45") // the EXIF date wins over the file's
        #expect(full.camera == "Shoebox SampleCam 1")
        #expect(full.lens == "Sample Lens 24mm")
        #expect(full.exposure == ["ISO 100", "24 mm", "ƒ/1.8", "1/120 s"])
    }

    @Test func infoSummaryForVideo() {
        let item = MediaItem(sourceID: UUID(), relativePath: "Videos/clip.mov", kind: .video, fileSize: 1_000_000, date: date(2026, 12, 2),
                             modificationDate: .now, pixelWidth: 1280, pixelHeight: 720, duration: 6)
        let bare = ViewerFormat.infoSummary(item: item, details: nil, calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(bare.badges == ["MOV"])
        #expect(bare.specs.hasPrefix("720p • 1280 × 720 • "))
        #expect(bare.exposure == ["0:06"])

        var details = MediaDetails()
        details.videoCodec = "H.264"
        details.frameRate = 15
        let full = ViewerFormat.infoSummary(item: item, details: details, calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(full.badges == ["H.264"])
        #expect(full.exposure == ["15 fps", "0:06"])

        #expect(ViewerFormat.videoResolution(width: 2160, height: 3840) == "4K")
        #expect(ViewerFormat.videoResolution(width: 640, height: 360) == nil)
        #expect(ViewerFormat.formatBadge(filename: "a.HEIC") == "HEIC")
        #expect(ViewerFormat.formatBadge(filename: "noextension") == nil)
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

    @Test func infoStyleFollowsPhotosOnEachDevice() {
        // iPad at regular width: a card over the media, portrait and landscape alike.
        #expect(ViewerInfoStyle(isPad: true, regularWidth: true, compactHeight: false) == .floating)
        // A narrow iPad window falls back to the iPhone layout.
        #expect(ViewerInfoStyle(isPad: true, regularWidth: false, compactHeight: false) == .stacked)
        // iPhone: under the media in portrait, beside it in landscape, Pro Max included.
        #expect(ViewerInfoStyle(isPad: false, regularWidth: false, compactHeight: false) == .stacked)
        #expect(ViewerInfoStyle(isPad: false, regularWidth: false, compactHeight: true) == .side)
        #expect(ViewerInfoStyle(isPad: false, regularWidth: true, compactHeight: true) == .side)
    }

    @Test func floatingInfoKeepsTheChromeUp() {
        let model = ViewerModel()
        model.infoFloats = true
        model.showInfo = true
        model.toggleChrome()
        #expect(model.chromeVisible)
        model.showInfo = false
        model.toggleChrome()
        #expect(!model.chromeVisible)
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

    @Test func stackedInfoKeepsTheChrome() {
        let items = makeItems(2)
        let model = ViewerModel()
        model.setItems(items, preferredID: items[0].id)

        // Info beside the media (iPad, Mac): a tap still toggles the chrome.
        model.showInfo = true
        model.toggleChrome()
        #expect(!model.chromeVisible)
        model.toggleChrome()

        // Info stacked under the media (portrait iPhone): a tap on the media does nothing.
        model.infoIsInline = true
        #expect(model.infoCoversChrome)
        model.toggleChrome()
        #expect(model.chromeVisible)

        model.showInfo = false
        #expect(!model.infoCoversChrome)
        model.toggleChrome()
        #expect(!model.chromeVisible)
    }

    @Test func stackedInfoDragDrivesTheModel() {
        let model = ViewerModel()
        model.setItems(makeItems(2), preferredID: nil)
        model.infoTravel = 500

        // A partial drag that is let go slowly goes back.
        model.beginInfoDrag()
        model.updateInfoDrag(translationY: -100)
        #expect(model.infoProgress == 0.2)
        #expect(!model.showInfo)
        model.endInfoDrag(velocityY: 0)
        #expect(!model.showInfo)
        #expect(model.infoProgress == 0)

        // A full drag commits; the drag back down from there puts it away.
        model.beginInfoDrag()
        model.updateInfoDrag(translationY: -400)
        model.endInfoDrag(velocityY: -50)
        #expect(model.showInfo)
        #expect(model.infoProgress == 1)
        model.beginInfoDrag()
        model.updateInfoDrag(translationY: 300)
        #expect(model.infoProgress == 0.4)
        model.endInfoDrag(velocityY: 200, cancelled: true)
        #expect(model.showInfo) // cancelled by the system: back where it started

        // The button moves the progress too.
        model.showInfo = false
        #expect(model.infoProgress == 0)
        #expect(!model.isDraggingInfo)
    }

    @Test func videosStartMutedAndUnmutingSticks() {
        let model = ViewerModel()
        #expect(model.videosMuted)
        model.toggleMuted()
        #expect(!model.videosMuted)
        // Paging does not reset the choice.
        model.setItems(makeItems(3), preferredID: nil)
        model.step(by: 1)
        #expect(!model.videosMuted)
    }
}
