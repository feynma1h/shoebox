import CoreGraphics
import Foundation
import VisionKit

// Subject lifting and Live Text in the viewer, as in Photos.
//
// Privacy: everything here runs on the device. The analyser is asked for text and
// machine-readable codes only, and the interaction never offers Visual Look Up (that
// one needs Apple's servers). Subject lifting needs no analysis type of its own: the
// interaction works it out on the device when it is first needed.

/// Pure rules for when the viewer analyses what it shows and how the analysis
/// overlay lines up with it. Kept free of UIKit / AppKit so it can be unit-tested.
nonisolated enum ViewerImageAnalysisRules {
    /// How long a photo or a paused frame must stay on screen before it is analysed,
    /// so flicking through a run of pages does not start (and cancel) an analysis on each.
    static let settleDelay: Duration = .milliseconds(350)

    // MARK: When to analyse

    /// A photo page is analysed once it is the page on screen and its sharp (screen-sized,
    /// edited if it has an edit) bitmap is in, not while only the grid thumbnail shows.
    /// (A swipe down keeps the analysis: the interaction just refuses to begin meanwhile.)
    static func mayAnalyzePhoto(isSupported: Bool, isCurrent: Bool, hasDecodedImage: Bool) -> Bool {
        isSupported && isCurrent && hasDecodedImage
    }

    /// A video's frame is analysed only while it stands still: paused, not being
    /// scrubbed, readable, on the page on screen.
    static func mayAnalyzeVideoFrame(isSupported: Bool, isCurrent: Bool, isPlaying: Bool, isScrubbing: Bool,
                                     hasStarted: Bool, failed: Bool) -> Bool {
        isSupported && isCurrent && hasStarted && !isPlaying && !isScrubbing && !failed
    }

    // MARK: Gestures

    /// What the viewer's other gestures are doing when a press on the media could
    /// start a subject lift, a text selection or a data-detector menu.
    struct GestureState: Equatable, Sendable {
        var isZooming = false
        var isZoomBouncing = false
        var isPageScrolling = false
        var isDismissing = false
        var isDraggingInfo = false
        /// The zoom view takes no input of its own (a swipe-down or info drag owns the touch).
        var isFrozen = false
    }

    /// Press-and-hold yields to every gesture already under way: a pinch (or its bounce
    /// back), a page turn, the swipe down and the info drag.
    static func interactionMayBegin(_ state: GestureState) -> Bool {
        !(state.isZooming || state.isZoomBouncing || state.isPageScrolling || state.isDismissing
          || state.isDraggingInfo || state.isFrozen)
    }

    /// A single tap (or click) on the media toggles the chrome, unless it is meant for the
    /// Live Text layer: it hits the Live Text button, clears a text selection, or lands on
    /// selectable text or on a data detector (a link, a phone number) that it opens.
    /// On iOS text takes taps only in Live Text mode (`textIsSelectable` = items highlighted);
    /// on the Mac text can always be selected with the pointer.
    static func tapTogglesChrome(hasActiveTextSelection: Bool, textIsSelectable: Bool, textAtPoint: Bool,
                                 dataDetectorAtPoint: Bool, liveTextButtonAtPoint: Bool = false) -> Bool {
        if liveTextButtonAtPoint || hasActiveTextSelection || dataDetectorAtPoint { return false }
        if textIsSelectable, textAtPoint { return false }
        return true
    }

    // MARK: Live Text button

    /// The Live Text button goes away with the chrome (immersive mode), under the info,
    /// and while a swipe is taking the viewer away.
    static func showsLiveTextButton(chromeVisible: Bool, infoShown: Bool, isDismissing: Bool) -> Bool {
        chromeVisible && !infoShown && !isDismissing
    }

    /// Height of the iOS viewer's bottom chrome above the safe area: the glass button row
    /// (48 pt plus 10 above, 4 below) and the filmstrip over it (42 pt, 12 apart), with a
    /// little air. The video controls add `videoTransportHeight` above that.
    static let bottomChromeHeight: CGFloat = 4 + 48 + 10 + 42 + 12
    static let videoTransportHeight: CGFloat = 44 + 12
    /// The top bar (back button and date pill) below the safe area.
    static let topChromeHeight: CGFloat = 44

    /// How far from each edge of the (full-screen) media view the Live Text button must
    /// stay to keep clear of the viewer's bars.
    static func liveTextClearance(safeArea: Insets, hasVideoTransport: Bool) -> Insets {
        Insets(top: safeArea.top + topChromeHeight,
               leading: safeArea.leading + 12,
               bottom: safeArea.bottom + bottomChromeHeight + (hasVideoTransport ? videoTransportHeight : 0),
               trailing: safeArea.trailing + 12)
    }

    /// VisionKit measures `supplementaryInterfaceContentInsets` from the edges of the
    /// media as drawn (its contents rect, clipped to the view), not from the view's. So
    /// the clearance from the view's edges shrinks by the gap between media and edge: a
    /// photo letterboxed well above the bars needs no inset at the bottom at all.
    static func liveTextInsets(clearance: Insets, content: CGRect, bounds: CGRect) -> Insets {
        let visible = content.intersection(bounds)
        guard !visible.isNull, visible.width > 0, visible.height > 0 else { return clearance }
        return Insets(top: max(0, clearance.top - (visible.minY - bounds.minY)),
                      leading: max(0, clearance.leading - (visible.minX - bounds.minX)),
                      bottom: max(0, clearance.bottom - (bounds.maxY - visible.maxY)),
                      trailing: max(0, clearance.trailing - (bounds.maxX - visible.maxX)))
    }

    struct Insets: Equatable, Sendable {
        var top: CGFloat = 0
        var leading: CGFloat = 0
        var bottom: CGFloat = 0
        var trailing: CGFloat = 0
    }

    // MARK: Geometry

    /// Where `content` is drawn, as the unit rectangle of `bounds` that VisionKit's
    /// `contentsRect` expects: (0, 0, 1, 1) when it fills the view exactly, larger than
    /// the unit square when a zoomed photo runs past the edges.
    static func contentsRect(of content: CGRect, in bounds: CGRect) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, content.width > 0, content.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return CGRect(x: (content.minX - bounds.minX) / bounds.width,
                      y: (content.minY - bounds.minY) / bounds.height,
                      width: content.width / bounds.width,
                      height: content.height / bounds.height)
    }

    /// The rectangle an aspect-fitted picture of `contentSize` takes, centred in `bounds`
    /// (how the player layer draws a video).
    static func aspectFitRect(contentSize: CGSize, in bounds: CGRect) -> CGRect {
        let fitted = ViewerMath.fittedSize(content: contentSize, in: bounds.size)
        guard fitted.width > 0, fitted.height > 0 else { return .zero }
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }
}

/// The one analyser the viewer uses, with its on-device configuration.
enum ViewerImageAnalyzer {
    /// Text (with data detectors) and machine-readable codes. Never `.visualLookUp`.
    nonisolated static var analysisTypes: ImageAnalyzer.AnalysisTypes { [.text, .machineReadableCode] }

    static var isSupported: Bool {
        #if DEBUG
        if !didLogSupport {
            didLogSupport = true
            DebugHooks.trace("ImageAnalyzer.isSupported=\(ImageAnalyzer.isSupported)")
        }
        #endif
        return ImageAnalyzer.isSupported
    }

    #if DEBUG
    private static var didLogSupport = false
    #endif

    private nonisolated static let analyzer = ImageAnalyzer()

    /// Analyses a decoded, upright bitmap (the viewer's images are already oriented).
    @concurrent
    nonisolated static func analyze(_ image: CGImage) async throws -> sending ImageAnalysis {
        try await analyzer.analyze(image, orientation: .up, configuration: ImageAnalyzer.Configuration(analysisTypes))
    }
}
