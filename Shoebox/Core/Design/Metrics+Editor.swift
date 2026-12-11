import CoreGraphics
import Foundation

/// Editor values that no system default, derived value or scaled value can replace.
/// See `Metrics` for the rule. Group them as `Scaled` (starting values for `@ScaledMetric`),
/// `Gesture` (distances and speeds), `Pixels` (decode and cache sizes) and `Math` (curves,
/// points per unit), each with a comment saying why it has to be a number.
extension Metrics {
    nonisolated enum Editor {}
}

extension Metrics.Editor {
    /// Decode sizes. They trade memory and render time against sharpness; no system default exists.
    nonisolated enum Pixels {
        /// The long side the photo editor decodes and renders at. The Mac window is usually larger.
        #if os(macOS)
        static let preview = 2560
        #else
        static let preview = 2048
        #endif
        /// The long side of the picture the filter tiles are rendered from.
        static let filterThumbnailSource: CGFloat = 220
        /// The long side of the video frame the Adjust, Filters and Crop tabs edit.
        static let videoFrame: CGFloat = 2048
        /// The long side of each frame in the trim bar's strip.
        static let trimStripFrame: CGFloat = 240
    }

    /// Video timing. AVFoundation needs explicit timescales and intervals; there are no defaults.
    nonisolated enum Video {
        /// Frames in the trim bar's strip; also the number of VoiceOver steps along it.
        static let stripFrameCount = 12
        /// The timescale for seeking: a common multiple of 24, 25, 30 and 60 fps.
        static let timescale: Int32 = 600
        /// How often the playhead follows playback.
        static let playheadUpdatesPerSecond: Int32 = 30
        /// Times this close count as the same frame (seconds).
        static let sameFrame = 0.001
        /// Playback restarts from the trim's start when the playhead is this close to its end
        /// (seconds), as a player does at the end of a clip.
        static let endSlack = 0.05
        /// The strip's frames may come from this close to the asked-for time at least (seconds).
        static let stripFrameTolerance = 0.05
        /// The player shows picture edits this long after the last change, so dragging a ruler
        /// doesn't rebuild the video composition on every step.
        static let compositionDelay: Duration = .milliseconds(150)
    }

    /// Hit areas and timings of gestures. Hit areas follow the Human Interface Guidelines'
    /// minimum touch target, which no API returns; they don't grow with text size.
    nonisolated enum Gesture {
        /// The crop box's corner and edge handles and the trim bar's handles are this wide to
        /// grab. The crop marks and trim handles are drawn half as wide, so they show where.
        static let handleGrab: CGFloat = 44
        /// As in Photos: after a crop handle is let go, the picture zooms to fit the new crop
        /// this long afterwards.
        static let cropSettleDelay: Duration = .seconds(1)
    }

    #if os(macOS)
    /// The Mac editor's window.
    nonisolated enum Window {
        /// The narrowest the window can be while the editor is open, as Photos for Mac raises its
        /// window's minimum from 750 to 820 pt when its editor opens (checked on screen). Ours is
        /// wider because Revert to Original sits beside the centred mode switch over the photo:
        /// about 690 pt for that side of the toolbar, plus the panel's 270. No system value
        /// covers both toolbar parts, and measuring them as the window grew sent AppKit round its
        /// constraint passes for good.
        static let minWidth: CGFloat = 980
    }
    #endif

    /// Starting values for `@ScaledMetric` in the custom-drawn controls (ruler, Adjust dial,
    /// filter strip, trim bar). Each grows with the reader's text size; everything else in
    /// those controls is worked out from these three.
    nonisolated enum Scaled {
        /// A round tool button's diameter and a filter tile's side. No system control has this
        /// shape, so its size starts from the photo's tile size in Photos.
        static let control: CGFloat = 52
        /// A long tick of the ruler. Short ticks are half as long and ticks are half of it apart;
        /// the ruler is twice as deep.
        static let tick: CGFloat = 16
        /// The smallest marks: the ruler's neutral dot, Original's dot, the picked tile's rim and
        /// shadow, the crop marks' thickness, the trim frame and the name pill's rounding.
        static let mark: CGFloat = 4
    }

    /// Curves and steps of the editing controls.
    nonisolated enum Math {
        /// Adjustments and filter strength are shown as whole numbers from −100 to 100, as Photos
        /// shows them; the recipe stores −1…1.
        static let displayScale = 100.0
        /// The Adjust and filter rulers have a tick every 5 of those steps. Straighten has one
        /// per degree.
        static let ticksPerUnit = 20.0
        /// Every fifth tick is long, and VoiceOver moves the ruler by that much.
        static let ticksPerMajor = 5
        /// The ruler's ticks fade to this opacity at its ends.
        static let rulerEndOpacity = 0.25
        /// The crop box's grid divides it in thirds while a handle is dragged (the rule of
        /// thirds), and a corner mark reaches at most that far along a side.
        static let cropGridDivisions = 3

        /// Where the filter strip draws a tile that is a whole number of tiles from its middle
        /// (Photos, iPhone: tiles 52, 52, 44, 36 pt wide, about 2 pt apart after the first).
        /// Drawn distance from the middle, in tiles…
        static let taperDistances: [Double] = [0, 1, 1.962, 2.769, 3.413, 3.904]
        /// …size along the strip…
        static let taperScales: [Double] = [1, 1, 0.846, 0.692, 0.538, 0.385]
        /// …and opacity (the tiles past the strip's faded ends are hidden).
        static let taperOpacities: [Double] = [1, 1, 1, 1, 1, 0]
    }
}
