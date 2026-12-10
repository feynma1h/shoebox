import CoreGraphics
import Foundation

/// Viewer values that no system default, derived value or scaled value can replace.
/// See `Metrics` for the rule. Group them as `Scaled` (starting values for `@ScaledMetric`),
/// `Gesture` (distances and speeds), `Pixels` (decode and cache sizes), `Math` (curves,
/// points per unit) and `Timing` (debounces and safety timeouts), each with a comment saying
/// why it has to be a number.
extension Metrics {
    nonisolated enum Viewer {
        /// Starting values for `@ScaledMetric` in custom-drawn parts that no system control
        /// draws. They grow with the reader's text size.
        nonisolated enum Scaled {
            /// The filmstrip's thumbnails. No system control shows a strip of thumbnails, so
            /// its cells have to be sized by hand: a portrait cell, the current one square.
            static let filmstripCellWidth: CGFloat = 20
            static let filmstripCellHeight: CGFloat = 30
            /// Space between cells, and the extra room either side of the current one.
            static let filmstripSpacing: CGFloat = 3
            static let filmstripCurrentGap: CGFloat = 12
            /// Corner radius of a cell (the current one gets twice this).
            static let filmstripCornerRadius: CGFloat = 2
            /// The Info card's width over the media (iPad, Mac). A grouped form has no width
            /// of its own (it takes what it is given) and the card floats free of any column,
            /// so it starts at the width a label and a value fit side by side at the default
            /// text size, and grows with the reader's text size. It never takes more than the
            /// safe area's width.
            static let infoCardWidth: CGFloat = 320
            /// The least corner of that card: the minimum of its `ConcentricRectangle`, which
            /// otherwise follows the window's corners. Over the Mac's media there is no
            /// container shape to follow, and a square card looks pasted on.
            static let infoCardCorner: CGFloat = 12
        }

        /// Distances and speeds that decide what a drag means. The system gestures they sit
        /// beside (UIPageViewController, UIScrollView) give no thresholds for a vertical swipe
        /// on top of them, so these are tuned by hand.
        nonisolated enum Gesture {
            /// A vertical swipe on the media must be this many times steeper than it is wide,
            /// so a diagonal page turn is not taken for one.
            static let verticalSwipeSteepness: CGFloat = 1.5
            /// A swipe up (or down) shows (or hides) the info card once it has travelled this far…
            static let infoToggleDistance: CGFloat = 70
            /// …or this far at this speed (points per second): a flick.
            static let infoFlickDistance: CGFloat = 20
            static let infoFlickSpeed: CGFloat = 600
            /// A reversal of a swipe down only counts past this distance, so the wobble of a
            /// finger at rest does not flip the outcome.
            static let dismissReversal: CGFloat = 4
            /// A Mac trackpad swipe turns the page after this much horizontal travel, when it
            /// is this many times wider than it is tall. AppKit's own swipe tracking needs a
            /// scroll view to page, which the viewer does not have.
            static let trackpadPageDistance: CGFloat = 60
            static let trackpadPageSteepness: CGFloat = 2
            /// A Mac mouse drag this short is a click, not a pan. AppKit has no public drag
            /// threshold for a custom view.
            static let clickSlop: CGFloat = 3
        }

        /// Shapes of the curves the viewer follows during a swipe down, and other ratios with
        /// no system counterpart.
        nonisolated enum Math {
            /// The media shrinks as it is dragged down: by `dismissScaleDrop` at most, half
            /// of that after `dismissScaleHalfTravel` points. Same in points on every screen.
            static let dismissScaleDrop: CGFloat = 0.40
            static let dismissScaleHalfTravel: CGFloat = 265
            /// The viewer's background stays opaque for the first `dismissFadeStart` points
            /// and is clear `dismissFadeLength` points later.
            static let dismissFadeStart: CGFloat = 15
            static let dismissFadeLength: CGFloat = 375
            /// The floating controls are gone after this much travel; on iPhone the filmstrip
            /// goes first, after `dismissFilmstripFadeLength`.
            static let dismissBarFadeLength: CGFloat = 100
            static let dismissFilmstripFadeLength: CGFloat = 20
            /// Sideways travel is damped: half as much media movement after this many points.
            static let dismissSidewaysDamping: CGFloat = 240
            /// The release spring's starting speed is bounded, in lengths per second, so a hard
            /// flick away from the target cannot throw the media far off first.
            static let springVelocityRange: ClosedRange<CGFloat> = -10...30
            /// A grid cell is a flight target when at least this share of it is on screen.
            static let flightTargetShare: CGFloat = 0.5
            /// A zoom scale within this of 1 counts as not zoomed.
            static let zoomTolerance: CGFloat = 0.01
            /// Past this zoom the photo is decoded at full resolution.
            static let fullResolutionZoom: CGFloat = 1.15
            /// Double-tap zoom fills the view, but zooms at least this far.
            static let doubleTapMinimumZoom: CGFloat = 2.5
            /// The most a photo zooms: at least `minimumMaximumZoom`, twice past one image pixel
            /// per screen pixel, never past `maximumZoom`.
            static let minimumMaximumZoom: CGFloat = 4
            static let maximumZoom: CGFloat = 64
            /// A bitmap is replaced once it is below this share of the wanted size (needs more
            /// detail) or above this multiple of it (holds too much memory).
            static let decodeShortfall: Double = 0.9
            static let decodeExcess: Double = 1.5
            /// A new bitmap whose aspect ratio differs by more than this relays out the zoom.
            static let aspectTolerance: CGFloat = 0.01
            /// The media above the stacked info (iPhone) is as tall as its aspect ratio asks at
            /// the full width, but takes at least the first share of the screen (a panorama
            /// stays visible) and at most the second (a tall photo leaves the info room to be
            /// read); an item of unknown shape takes `infoMediaShareUnknown`.
            static let infoMediaShare: ClosedRange<CGFloat> = 0.25...0.48
            static let infoMediaShareUnknown: CGFloat = 0.4
            /// Velocities come in points per second, a scroll view's deceleration rate per
            /// millisecond.
            static let millisecondsPerSecond: CGFloat = 1000
        }

        /// Pixel and memory budgets. These trade memory and decode time against sharpness.
        nonisolated enum Pixels {
            /// Upper bound for a "full resolution" bitmap, so one gigantic scan cannot exhaust
            /// memory. The Mac has more to spare.
            #if os(macOS)
            static let maxFullResolution = 80_000_000
            #else
            static let maxFullResolution = 40_000_000
            #endif
            /// The smallest bitmap a page decodes, whatever the view size.
            static let minimumDecode = 256
            /// A page's first picture, from the thumbnail cache, before the sharp one arrives.
            static let preview = 512
            /// A video's poster until its first frame plays.
            static let videoPoster = 1600
            /// Live Text gains nothing on a video frame past this size, and a 4K / 8K frame is a
            /// lot of memory.
            static let videoFrameForAnalysis = 3840
            /// Decode requests are grouped in buckets this many pixels wide, so a resize by a
            /// few points does not decode again.
            static let decodeBucket: CGFloat = 32
            /// How many filmstrip thumbnails stay in memory.
            static let filmstripCacheCount = 200
        }

        /// Counts with no system default.
        nonisolated enum Limits {
            /// A bulk action's failure alert names this many files, then "and n more": enough
            /// to show what went wrong without an alert taller than the screen.
            static let failuresListed = 3
        }

        /// Debounces and safety timeouts. No system default exists for how long to wait
        /// before doing expensive work.
        nonisolated enum Timing {
            /// How long a photo or a paused frame must stay on screen before it is analysed,
            /// so flicking through a run of pages does not start (and cancel) one on each.
            static let analysisSettle: Duration = .milliseconds(350)
            /// Size and zoom changes arrive in bursts (rotation, the inspector opening): a
            /// sharper decode waits this long for them to settle.
            static let decodeSettle: Duration = .milliseconds(120)
            /// Filmstrip cells fly past while scrubbing; only cells still there after this load.
            static let filmstripLoadDelay: Duration = .milliseconds(60)
            /// How often the video position is read while playing.
            static let playbackTicksPerSecond: Int32 = 20
            /// A finger that has not moved for this long before it lifts is let go at rest:
            /// UIKit still reports the speed of its last movement.
            static let fingerAtRest: TimeInterval = 0.08
            /// A video this close to its end counts as at the end.
            static let videoEndTolerance: Double = 0.05
            /// After asking to eject a drive, the player comes back if the drive is still there
            /// this much later.
            static let ejectRetry: Duration = .seconds(2)
        }
    }
}
