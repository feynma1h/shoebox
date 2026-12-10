import CoreGraphics

/// Library values that no system default, derived value or scaled value can replace.
/// See `Metrics` for the rule. Group them as `Scaled` (starting values for `@ScaledMetric`),
/// `Gesture` (distances and speeds), `Pixels` (decode and cache sizes), `Timing` (waits with no
/// system event to wait for) and `Math` (ratios), each with a comment saying why it has to be a
/// number.
extension Metrics {
    nonisolated enum Library {
        /// Starting values for `@ScaledMetric`: custom-drawn parts with no system size, which
        /// grow with the reader's text size.
        enum Scaled {
            /// The grid's cell width at the default zoom level; the other levels are this times
            /// powers of `Math.zoomStep`. No system grid picks a thumbnail size.
            static let gridCell: CGFloat = 128
            /// The gap between thumbnails: a hairline that lets each photo read on its own.
            /// System grid spacing is several times wider and would break the wall of photos.
            static let gridSpacing: CGFloat = 2
            /// Narrowest a Years or Months card gets before another column fits (the `.adaptive`
            /// grid minimum). A card is a photo with its title over it, so it needs room that no
            /// system size gives.
            static let yearCardMinimum: CGFloat = 420
            static let monthCardMinimum: CGFloat = 330
            /// Narrowest a folder tile gets before another column fits.
            static let folderTileMinimum: CGFloat = 104
            /// Narrowest a Recently Deleted cell gets. The Mac's pointer and larger windows suit
            /// larger cells than a phone.
            static let deletedCellMinimumMac: CGFloat = 140
            static let deletedCellMinimumPhone: CGFloat = 100
            /// How far a corner badge (video length, selection mark, days left) sits from the
            /// cell's edges. The cells are too small for the system's standard padding.
            static let badgeInset: CGFloat = 4
            /// The corner of a Years or Months card and a folder tile: the minimum of their
            /// `ConcentricRectangle`, which is what it uses inside a scroll view (no container
            /// shape to follow). The system's rounded button shape grows with the card and cuts
            /// into the year on it.
            static let cardCorner: CGFloat = 12
            /// The Mac's selection outline around a cell. Thumbnails have no system selection
            /// style, and a hairline disappears against a busy photo.
            static let selectionOutline: CGFloat = 3
        }

        /// Distances and speeds of gestures, tuned by hand; no system gesture has them.
        enum Gesture {
            /// A pinch that grows past this ratio of where the last step happened zooms in one
            /// level; one that shrinks below `pinchOut` zooms out.
            static let pinchIn: CGFloat = 1.35
            static let pinchOut: CGFloat = 0.74
            /// While swiping to select, a finger this close to the top or bottom of the grid
            /// scrolls it…
            static let autoScrollEdge: CGFloat = 70
            /// …at up to this many points per second (at the very edge).
            static let autoScrollSpeed: CGFloat = 840
            /// How often the auto-scroll moves the grid: a frame at 60 Hz. The scroll view has
            /// no display-link hook in SwiftUI.
            static let autoScrollTick: Duration = .milliseconds(16)
            /// Swipe to select starts only on a sideways swipe: the horizontal movement (plus
            /// this many seconds of velocity) must beat the vertical by `sidewaysBias`.
            static let swipeVelocityLookahead: CGFloat = 0.02
            static let sidewaysBias: CGFloat = 1.2
        }

        /// Memory budgets: they trade memory against scrolling smoothness, so no system
        /// default exists for them.
        enum Pixels {
            /// The decoded-thumbnail cache for cells (bytes): the Mac has more memory to spare.
            static let cellCacheMac = 384 << 20
            static let cellCachePhone = 128 << 20
            /// Thumbnail requests in flight at once: enough to keep the decoders busy without
            /// starving the concurrency pool.
            static let concurrentThumbnailLoads = 8
        }

        /// Waits for something no system event reports.
        enum Timing {
            /// Search waits this long after the last key press before it runs.
            static let searchDebounce: Duration = .milliseconds(200)
            /// While a cell's long-press menu is open, the grid checks this often whether it
            /// closed (the menu reports no close to the grid).
            static let menuClosedPoll: Duration = .milliseconds(100)
            /// The iOS viewer zooms out of its cell for about this long after opening, so the
            /// grid leaves its scroll position alone until then…
            static let viewerOpening: Duration = .milliseconds(450)
            /// …and after paging or a new layout gives the cell this long to report its frame…
            static let viewerCellReport: Duration = .milliseconds(120)
            /// …and, after jumping to a far row, this long to lay it out.
            static let gridRowLayout: Duration = .milliseconds(60)
            /// The full-screen viewer's dismissal, before the folder picker can be presented.
            static let viewerDismissal: Duration = .milliseconds(600)
            /// How long a cell left behind by the viewer keeps its copied picture after closing.
            static let leftBehindCell: Duration = .milliseconds(1500)
            /// How long a drive notice stays: a disconnect is read at a glance, a reconnect offers
            /// a button.
            static let disconnectedNotice: Duration = .seconds(4)
            static let reconnectedNotice: Duration = .seconds(10)
        }

        /// Ratios with no system equivalent.
        enum Math {
            /// Each zoom level's cell is this many times the next denser one's.
            static let zoomStep: CGFloat = 1.5
            /// Zoom levels on each side of the default one.
            static let zoomLevelsDenser = 2
            static let zoomLevelsLarger = 2
            /// Width over height of a Years card (4:3) and a Months card (3:2), as in Photos.
            static let yearCardAspect: CGFloat = 4.0 / 3.0
            static let monthCardAspect: CGFloat = 3.0 / 2.0
        }
    }
}
