import CoreGraphics
import Foundation

/// Pure geometry / indexing helpers for the viewer. No UI, no isolation: unit-tested.
nonisolated enum ViewerMath {
    private typealias M = Metrics.Viewer.Math
    private typealias G = Metrics.Viewer.Gesture

    // MARK: Index windowing

    /// Indices within `radius` of `index`, clamped to `0..<count`.
    static func window(around index: Int, count: Int, radius: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let center = min(max(index, 0), count - 1)
        return max(0, center - radius)..<min(count, center + radius + 1)
    }

    /// Where to land after the item list changed underneath the viewer.
    /// - Returns: the new index, or nil when nothing is left to show (close the viewer).
    static func resolvedIndex(previousIndex: Int, indexOfCurrentID: Int?, newCount: Int) -> Int? {
        guard newCount > 0 else { return nil }
        if let indexOfCurrentID { return indexOfCurrentID }
        // The current item vanished: the item that slid into its slot is the nearest one.
        return min(max(previousIndex, 0), newCount - 1)
    }

    /// Index of the item with `id`. Looks at `hint` and its neighbours first, because
    /// nearly every lookup is for the item on screen or the one next to it; only a jump
    /// to somewhere unrelated pays for a scan of the (possibly 100,000-item) list.
    static func index(of id: MediaItem.ID, in items: [MediaItem], near hint: Int?) -> Int? {
        if let hint {
            for candidate in [hint, hint + 1, hint - 1] where items.indices.contains(candidate) && items[candidate].id == id {
                return candidate
            }
        }
        return items.firstIndex { $0.id == id }
    }

    // MARK: Fitting

    /// Aspect-fit size of `content` inside `container`.
    static func fittedSize(content: CGSize, in container: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        return CGSize(width: content.width * scale, height: content.height * scale)
    }

    /// Longest side, in pixels, needed to show `imageSize` aspect-fitted in `viewSize` points.
    static func fitPixelTarget(imageSize: CGSize, viewSize: CGSize, displayScale: CGFloat) -> Int {
        let fitted = fittedSize(content: imageSize, in: viewSize)
        let longest = max(fitted.width, fitted.height) * max(displayScale, 1)
        return max(Metrics.Viewer.Pixels.minimumDecode, Int(longest.rounded(.up)))
    }

    /// Longest side to decode at for "full resolution", keeping the bitmap under `maxPixels`.
    static func fullPixelTarget(fullSize: CGSize, maxPixels: Int) -> Int {
        let longest = max(fullSize.width, fullSize.height)
        let pixels = fullSize.width * fullSize.height
        guard pixels > CGFloat(maxPixels), pixels > 0 else { return max(1, Int(longest.rounded())) }
        return max(1, Int((longest * (CGFloat(maxPixels) / pixels).squareRoot()).rounded(.down)))
    }

    /// Decides whether the bitmap in hand should be replaced.
    /// - Parameters:
    ///   - currentLongSide: longest side of what is displayed (0 for a low-quality preview).
    ///   - desiredLongSide: what the current zoom / view size calls for.
    ///   - fullLongSide: longest side of the file itself, when known (never decode past it).
    /// - Returns: the size to decode at, or nil to keep the current bitmap.
    static func decodeTarget(currentLongSide: Int, desiredLongSide: Int, fullLongSide: Int?) -> Int? {
        let target = min(desiredLongSide, fullLongSide ?? desiredLongSide)
        guard target > 0 else { return nil }
        if Double(currentLongSide) < Double(target) * M.decodeShortfall { return target } // need more detail
        if Double(currentLongSide) > Double(desiredLongSide) * M.decodeExcess { return target } // release memory
        return nil
    }

    // MARK: Zoom (zoom scale 1 == aspect-fit)

    /// Past this zoom scale a photo counts as zoomed in.
    static let zoomedThreshold = 1 + M.zoomTolerance

    /// Largest useful zoom: twice past the point where one image pixel covers one screen pixel.
    static func maximumZoom(fullPixelSize: CGSize, fittedSize: CGSize, displayScale: CGFloat) -> CGFloat {
        let fittedLongest = max(fittedSize.width, fittedSize.height) * max(displayScale, 1)
        guard fittedLongest > 0 else { return M.minimumMaximumZoom }
        let native = max(fullPixelSize.width, fullPixelSize.height) / fittedLongest
        return min(max(native * 2, M.minimumMaximumZoom), M.maximumZoom)
    }

    /// Zoom scale for a double-tap from the fitted state: fill the view, but at least a set minimum.
    static func doubleTapZoom(fittedSize: CGSize, container: CGSize, maximum: CGFloat) -> CGFloat {
        guard fittedSize.width > 0, fittedSize.height > 0 else { return 1 }
        let fill = max(container.width / fittedSize.width, container.height / fittedSize.height)
        return min(max(fill, M.doubleTapMinimumZoom), max(maximum, 1))
    }

    /// Rect (in unzoomed content coordinates) that, zoomed to fill `container`, yields `scale` centred on `center`.
    static func zoomRect(center: CGPoint, scale: CGFloat, container: CGSize) -> CGRect {
        let scale = max(scale, M.zoomTolerance)
        let size = CGSize(width: container.width / scale, height: container.height / scale)
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Content offset that keeps a normalised content point centred, clamped to the scrollable range.
    static func clampedOffset(anchor: CGPoint, contentSize: CGSize, bounds: CGSize) -> CGPoint {
        func axis(_ a: CGFloat, _ content: CGFloat, _ view: CGFloat) -> CGFloat {
            min(max(a * content - view / 2, 0), max(0, content - view))
        }
        return CGPoint(x: axis(anchor.x, contentSize.width, bounds.width), y: axis(anchor.y, contentSize.height, bounds.height))
    }

    // MARK: Swipe-down dismissal (curves first measured against Photos)

    /// Hermite ease between 0 and 1, clamped outside.
    static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t) // literal-ok: the smoothstep polynomial itself
    }

    /// Scale of the media `translationY` points into a downward drag: it shrinks smoothly,
    /// levelling off at `1 - dismissScaleDrop`. The same in points on every screen.
    /// Horizontal travel and upward travel do not scale.
    static func dismissScale(translationY: CGFloat) -> CGFloat {
        let travel = max(translationY, 0)
        let half = M.dismissScaleHalfTravel
        return 1 - M.dismissScaleDrop * travel * travel / (travel * travel + half * half)
    }

    /// Opacity of the viewer's background over the grid: opaque at first, then fading out
    /// along a smooth curve. Vertical distance only, the same in both directions.
    static func dismissBackgroundOpacity(translationY: CGFloat) -> CGFloat {
        1 - smoothstep((translationY - M.dismissFadeStart) / M.dismissFadeLength)
    }

    /// Opacity of the floating controls (video controls, filmstrip), gone a short way
    /// into the drag.
    static func dismissBarOpacity(translationY: CGFloat) -> CGFloat {
        min(max(1 - translationY / M.dismissBarFadeLength, 0), 1)
    }

    /// Opacity of the filmstrip. On an iPhone it is the first thing to go; on an iPad it
    /// fades together with the other controls.
    static func dismissFilmstripOpacity(translationY: CGFloat, fadesWithBars: Bool) -> CGFloat {
        fadesWithBars
            ? dismissBarOpacity(translationY: translationY)
            : min(max(1 - translationY / M.dismissFilmstripFadeLength, 0), 1)
    }

    /// How far the media moves for a finger translation: 1:1 vertically, damped sideways.
    static func dismissOffset(translation: CGSize) -> CGSize {
        CGSize(width: translation.width / (1 + abs(translation.width) / M.dismissSidewaysDamping),
               height: translation.height)
    }

    /// Scale about the centre of the container, and the offset of that centre.
    struct DismissPose: Equatable, Sendable {
        var scale: CGFloat = 1
        var offset: CGSize = .zero

        static let rest = DismissPose()

        /// Where `rect` (in the container's coordinates) is drawn under this pose.
        func apply(to rect: CGRect, container: CGSize) -> CGRect {
            let center = CGPoint(x: container.width / 2, y: container.height / 2)
            return CGRect(x: center.x + (rect.minX - center.x) * scale + offset.width,
                          y: center.y + (rect.minY - center.y) * scale + offset.height,
                          width: rect.width * scale, height: rect.height * scale)
        }
    }

    /// Pose of the media while it is dragged: scaled about the point that was grabbed
    /// (so that point stays under the finger), then moved with the finger.
    static func dismissDragPose(container: CGSize, grab: CGPoint, translation: CGSize) -> DismissPose {
        let scale = dismissScale(translationY: translation.height)
        let moved = dismissOffset(translation: translation)
        let center = CGPoint(x: container.width / 2, y: container.height / 2)
        return DismissPose(scale: scale,
                           offset: CGSize(width: (grab.x - center.x) * (1 - scale) + moved.width,
                                          height: (grab.y - center.y) * (1 - scale) + moved.height))
    }

    /// Decides what lifting the finger does: the viewer closes if the finger was last
    /// travelling downward and the drag is taken back if it was last travelling upward.
    /// A reversal only counts once it exceeds `hysteresis`, so the wobble of a finger
    /// at rest does not flip the outcome. Distance and speed play no part.
    struct DismissDirection: Equatable, Sendable {
        static let hysteresis = Metrics.Viewer.Gesture.dismissReversal

        /// A dismiss drag always starts downward.
        private(set) var isDownward = true
        /// Furthest point reached in the current direction.
        private var extreme: CGFloat = 0

        init() {}

        mutating func track(translationY y: CGFloat) {
            if isDownward {
                if y >= extreme {
                    extreme = y
                } else if extreme - y > Self.hysteresis {
                    isDownward = false
                    extreme = y
                }
            } else {
                if y <= extreme {
                    extreme = y
                } else if y - extreme > Self.hysteresis {
                    isDownward = true
                    extreme = y
                }
            }
        }

        var shouldDismiss: Bool { isDownward }
    }

    // MARK: Flight into the grid cell

    static func interpolate(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }

    /// Pose that draws the media (resting at `media` in the container) aspect-filling
    /// `rect`: its centre on the rect's centre, covering it on both axes.
    static func fillPose(media: CGRect, filling rect: CGRect, container: CGSize) -> DismissPose {
        guard media.width > 0, media.height > 0 else { return .rest }
        let scale = max(rect.width / media.width, rect.height / media.height)
        let center = CGPoint(x: container.width / 2, y: container.height / 2)
        // The media's own centre may sit off the container's centre (stacked layouts).
        return DismissPose(scale: scale,
                           offset: CGSize(width: rect.midX - center.x - (media.midX - center.x) * scale,
                                          height: rect.midY - center.y - (media.midY - center.y) * scale))
    }

    /// One moment of the flight from the dragged pose into the grid cell. The visible
    /// rectangle goes in a straight line from the media's dragged frame to the cell,
    /// and the media stays aspect-filled inside it, so the picture morphs from its own
    /// shape into the cell's square crop.
    /// - Parameters:
    ///   - media: the media's frame at rest, in the container's coordinates.
    ///   - visible: the part of it on screen at rest (differs from `media` when zoomed in).
    ///   - start: the pose the finger left it in.
    ///   - cell: the grid cell's frame, in the container's coordinates.
    ///   - progress: 0 at release, 1 on the cell (a spring may overshoot either end).
    static func flight(media: CGRect, visible: CGRect, start: DismissPose, cell: CGRect,
                       container: CGSize, progress: CGFloat) -> (pose: DismissPose, clip: CGRect) {
        let frame = interpolate(start.apply(to: media, container: container), cell, progress)
        let clip = interpolate(start.apply(to: visible, container: container), cell, progress)
        return (fillPose(media: media, filling: frame, container: container), clip)
    }

    /// Initial velocity for a spring that animates a 0...1 progress along the line from
    /// `start` to `end`, for a finger leaving at `velocity` points per second: the part of
    /// the velocity along that line, as a fraction of its length per second.
    static func flightInitialVelocity(from start: CGPoint, to end: CGPoint, velocity: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 1 else { return 0 }
        // Bounded so a hard flick away from the cell cannot throw the media far off first.
        let range = M.springVelocityRange
        return min(max((velocity.x * dx + velocity.y * dy) / lengthSquared, range.lowerBound), range.upperBound)
    }

    /// Whether the cell is on screen enough to fly into: enough of it inside `bounds`.
    static func isFlightTarget(_ cell: CGRect, in bounds: CGRect) -> Bool {
        guard cell.width > 1, cell.height > 1 else { return false }
        let shown = cell.intersection(bounds)
        guard !shown.isNull else { return false }
        return shown.width * shown.height >= cell.width * cell.height * M.flightTargetShare
    }

    // MARK: Swipe up for info (card over the media)

    /// Whether a finished drag should reveal (upward) or hide (downward) the info card.
    static func shouldToggleInfo(translationY: CGFloat, velocityY: CGFloat, revealing: Bool) -> Bool {
        let distance = revealing ? -translationY : translationY
        let speed = revealing ? -velocityY : velocityY
        return distance > G.infoToggleDistance || (distance > G.infoFlickDistance && speed > G.infoFlickSpeed)
    }

    // MARK: Info stacked under the media (iPhone)
    //
    // One progress value, 0 with the info put away and 1 with it shown, drives the media's
    // frame, the panel's position and the chrome's fade. A drag moves it 1:1 with the finger:
    // `travel` points of finger movement take it from one end to the other.

    /// Finger travel between info hidden and info shown: the distance the top of the
    /// panel moves, from the bottom of the screen to just under the media.
    static func infoTravel(container: CGSize, mediaHeight: CGFloat) -> CGFloat {
        max(container.height - mediaHeight, 1)
    }

    /// Progress for a drag that began at `start` and has moved `translationY` points
    /// (upward is negative and reveals). Clamped to 0...1.
    static func infoProgress(start: CGFloat, translationY: CGFloat, travel: CGFloat) -> CGFloat {
        min(max(start - translationY / max(travel, 1), 0), 1)
    }

    /// Where a released drag would come to rest if it coasted on, as a scroll view's normal
    /// deceleration would carry it. `rate` is the share of speed kept each millisecond
    /// (`UIScrollView.DecelerationRate.normal`).
    static func infoProjectedProgress(progress: CGFloat, velocityY: CGFloat, travel: CGFloat, rate: CGFloat) -> CGFloat {
        let perMillisecond = velocityY / M.millisecondsPerSecond
        let coast = perMillisecond * rate / (1 - rate)
        return progress - coast / max(travel, 1)
    }

    /// The velocity to act on at release. UIKit can report the speed of the last movement
    /// even after the finger rested before lifting; a finger that has not moved for a
    /// moment is let go at rest.
    static func releaseVelocity(reported: CGFloat, sinceLastMove: TimeInterval) -> CGFloat {
        sinceLastMove > Metrics.Viewer.Timing.fingerAtRest ? 0 : reported
    }

    /// Whether a released drag settles with the info shown: the side the projected
    /// position is on.
    static func infoSettlesShown(progress: CGFloat, velocityY: CGFloat, travel: CGFloat, rate: CGFloat) -> Bool {
        infoProjectedProgress(progress: progress, velocityY: velocityY, travel: travel, rate: rate) >= 0.5
    }

    /// Initial velocity for the spring that settles the progress from `progress` to
    /// `target`, carrying on at the finger's speed: progress per second as a fraction of
    /// the distance left (SwiftUI's convention for `initialVelocity`).
    static func infoSpringVelocity(progress: CGFloat, target: CGFloat, velocityY: CGFloat, travel: CGFloat) -> CGFloat {
        let remaining = target - progress
        guard abs(remaining) > M.zoomTolerance else { return 0 }
        let perSecond = -velocityY / max(travel, 1)
        let range = M.springVelocityRange
        return min(max(perSecond / remaining, range.lowerBound), range.upperBound)
    }

    /// The media's resting frame with the info shown: the full width, `mediaHeight` tall,
    /// at the top of the screen (aspect-filled into it, so it may be cropped).
    static func infoMediaBand(container: CGSize, mediaHeight: CGFloat) -> CGRect {
        CGRect(x: 0, y: 0, width: container.width, height: mediaHeight)
    }

    /// Pose and clip of the media at `progress`: its fitted frame on the full stage at 0,
    /// aspect-filling the top band at 1, in a straight line in between.
    /// - Parameters:
    ///   - media: the media's aspect-fitted frame on the full stage.
    ///   - container: the stage.
    ///   - mediaHeight: the band's height with the info shown.
    static func infoRevealPose(media: CGRect, container: CGSize, mediaHeight: CGFloat,
                               progress: CGFloat) -> (pose: DismissPose, clip: CGRect) {
        let band = infoMediaBand(container: container, mediaHeight: mediaHeight)
        let frame = interpolate(media, band, progress)
        let clipHeight = container.height + (mediaHeight - container.height) * progress
        let clip = CGRect(x: 0, y: 0, width: container.width, height: max(clipHeight, 0))
        return (fillPose(media: media, filling: frame, container: container), clip)
    }

    /// Top of the panel at `progress`: off the bottom of the screen at 0, just under the
    /// media at 1. It moves with the finger.
    static func infoPanelTop(container: CGSize, mediaHeight: CGFloat, progress: CGFloat) -> CGFloat {
        container.height + (mediaHeight - container.height) * progress
    }

    /// Height of the media above the stacked info: what the item needs at the full width
    /// (its aspect ratio), kept to a share of the screen so neither the media nor the info
    /// gets squeezed out.
    static func infoMediaHeight(container: CGSize, aspectRatio: CGFloat?) -> CGFloat {
        guard container.width > 0, container.height > 0 else { return 0 }
        let natural = aspectRatio.flatMap { $0 > 0 ? container.width / $0 : nil }
            ?? container.height * M.infoMediaShareUnknown
        let share = M.infoMediaShare
        return min(max(natural, container.height * share.lowerBound), container.height * share.upperBound).rounded()
    }

    // MARK: Filmstrip

    /// Fractional item position for a drag that started at `start` and moved `translation` points.
    static func filmstripPosition(start: Double, translation: CGFloat, step: CGFloat, count: Int) -> Double {
        guard count > 0, step > 0 else { return 0 }
        return min(max(start - Double(translation / step), 0), Double(count - 1))
    }
}
