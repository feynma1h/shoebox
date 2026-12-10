import CoreGraphics
import Testing
@testable import Shoebox

struct ViewerImageAnalysisTests {
    typealias Rules = ViewerImageAnalysisRules

    // MARK: When analysis may start

    @Test func photoIsAnalysedOnlyOnScreenWithItsSharpBitmap() {
        #expect(Rules.mayAnalyzePhoto(isSupported: true, isCurrent: true, hasDecodedImage: true))
        #expect(!Rules.mayAnalyzePhoto(isSupported: false, isCurrent: true, hasDecodedImage: true))
        // A neighbour page is never analysed.
        #expect(!Rules.mayAnalyzePhoto(isSupported: true, isCurrent: false, hasDecodedImage: true))
        // Only the grid thumbnail is in so far.
        #expect(!Rules.mayAnalyzePhoto(isSupported: true, isCurrent: true, hasDecodedImage: false))
    }

    @Test func videoFrameIsAnalysedOnlyWhileStandingStill() {
        func may(playing: Bool = false, scrubbing: Bool = false, started: Bool = true, failed: Bool = false,
                 current: Bool = true, supported: Bool = true) -> Bool {
            Rules.mayAnalyzeVideoFrame(isSupported: supported, isCurrent: current, isPlaying: playing,
                                       isScrubbing: scrubbing, hasStarted: started, failed: failed)
        }
        #expect(may())
        #expect(!may(playing: true))
        #expect(!may(scrubbing: true))
        #expect(!may(started: false))
        #expect(!may(failed: true))
        #expect(!may(current: false))
        #expect(!may(supported: false))
    }

    // MARK: Gestures

    @Test func pressYieldsToEveryGestureUnderWay() {
        #expect(Rules.interactionMayBegin(.init()))
        #expect(!Rules.interactionMayBegin(.init(isZooming: true)))
        #expect(!Rules.interactionMayBegin(.init(isZoomBouncing: true)))
        #expect(!Rules.interactionMayBegin(.init(isPageScrolling: true)))
        #expect(!Rules.interactionMayBegin(.init(isDismissing: true)))
        #expect(!Rules.interactionMayBegin(.init(isDraggingInfo: true)))
        #expect(!Rules.interactionMayBegin(.init(isFrozen: true)))
    }

    @Test func tapOnEmptyMediaTogglesChrome() {
        #expect(Rules.tapTogglesChrome(hasActiveTextSelection: false, textIsSelectable: false,
                                       textAtPoint: false, dataDetectorAtPoint: false))
        // Text outside Live Text mode (iOS) does not take taps.
        #expect(Rules.tapTogglesChrome(hasActiveTextSelection: false, textIsSelectable: false,
                                       textAtPoint: true, dataDetectorAtPoint: false))
    }

    @Test func tapMeantForLiveTextLeavesChromeAlone() {
        // Clears the selection instead.
        #expect(!Rules.tapTogglesChrome(hasActiveTextSelection: true, textIsSelectable: false,
                                        textAtPoint: false, dataDetectorAtPoint: false))
        // Highlighted (Live Text mode) or always-selectable (Mac) text.
        #expect(!Rules.tapTogglesChrome(hasActiveTextSelection: false, textIsSelectable: true,
                                        textAtPoint: true, dataDetectorAtPoint: false))
        // Opens a link or phone number.
        #expect(!Rules.tapTogglesChrome(hasActiveTextSelection: false, textIsSelectable: false,
                                        textAtPoint: false, dataDetectorAtPoint: true))
        // The Live Text button itself.
        #expect(!Rules.tapTogglesChrome(hasActiveTextSelection: false, textIsSelectable: false,
                                        textAtPoint: false, dataDetectorAtPoint: false, liveTextButtonAtPoint: true))
    }

    // MARK: Live Text button

    @Test func liveTextButtonFollowsChromeInfoAndDismissal() {
        #expect(Rules.showsLiveTextButton(chromeVisible: true, infoShown: false, isDismissing: false))
        #expect(!Rules.showsLiveTextButton(chromeVisible: false, infoShown: false, isDismissing: false))
        #expect(!Rules.showsLiveTextButton(chromeVisible: true, infoShown: true, isDismissing: false))
        #expect(!Rules.showsLiveTextButton(chromeVisible: true, infoShown: false, isDismissing: true))
    }

    @Test func clearanceKeepsButtonClearOfTheChrome() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 900)
        let safe = CGRect(x: 0, y: 110, width: 400, height: 700)
        let controls = CGRect(x: 0, y: 700, width: 400, height: 110)
        let layout = ViewerChromeLayout(bounds: bounds, safeFrame: safe, floatingControls: controls)
        let clearance = Rules.liveTextClearance(layout: layout)
        // Below the top bar, above the floating controls (which sit above the bottom bar).
        #expect(clearance.top >= safe.minY - bounds.minY)
        #expect(bounds.maxY - clearance.bottom <= controls.minY)
        #expect(bounds.maxY - clearance.bottom <= safe.maxY)
        // With the controls gone, only the bars count.
        let bare = Rules.liveTextClearance(layout: ViewerChromeLayout(bounds: bounds, safeFrame: safe))
        #expect(bare.bottom == bounds.maxY - safe.maxY)
        #expect(bare.leading == 0 && bare.trailing == 0)
    }

    @Test func insetsShrinkByTheGapBetweenMediaAndEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        let clearance = Rules.Insets(top: 100, leading: 12, bottom: 150, trailing: 12)
        // A wide photo letterboxed in the middle: 250 pt of black above and below.
        let letterboxed = Rules.liveTextInsets(clearance: clearance,
                                               content: CGRect(x: 0, y: 250, width: 400, height: 300), bounds: bounds)
        #expect(letterboxed == Rules.Insets(top: 0, leading: 12, bottom: 0, trailing: 12))
        // A tall photo filling the screen: the full clearance applies.
        let full = Rules.liveTextInsets(clearance: clearance, content: bounds, bounds: bounds)
        #expect(full == clearance)
        // Zoomed past every edge: measured from the visible part, i.e. the view's edges.
        let zoomed = Rules.liveTextInsets(clearance: clearance,
                                          content: CGRect(x: -300, y: -500, width: 1200, height: 2000), bounds: bounds)
        #expect(zoomed == clearance)
        // Partly letterboxed: only the remainder of the clearance.
        let partial = Rules.liveTextInsets(clearance: clearance,
                                           content: CGRect(x: 0, y: 40, width: 400, height: 700), bounds: bounds)
        #expect(partial == Rules.Insets(top: 60, leading: 12, bottom: 90, trailing: 12))
    }

    // MARK: Geometry

    @Test func contentsRectIsUnitRectOfBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        #expect(Rules.contentsRect(of: bounds, in: bounds) == CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(Rules.contentsRect(of: CGRect(x: 0, y: 200, width: 400, height: 400), in: bounds)
                == CGRect(x: 0, y: 0.25, width: 1, height: 0.5))
        // Zoomed in: larger than the unit square, offset by the pan.
        #expect(Rules.contentsRect(of: CGRect(x: -400, y: -800, width: 1200, height: 2400), in: bounds)
                == CGRect(x: -1, y: -1, width: 3, height: 3))
        // Bounds with an origin (a scrolled view): measured from it.
        #expect(Rules.contentsRect(of: CGRect(x: 100, y: 100, width: 400, height: 800),
                                   in: CGRect(x: 100, y: 100, width: 400, height: 800))
                == CGRect(x: 0, y: 0, width: 1, height: 1))
        // Degenerate input falls back to the whole view.
        #expect(Rules.contentsRect(of: .zero, in: bounds) == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func videoFrameIsAspectFittedAndCentred() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        #expect(Rules.aspectFitRect(contentSize: CGSize(width: 1920, height: 1080), in: bounds)
                == CGRect(x: 0, y: 287.5, width: 400, height: 225))
        #expect(Rules.aspectFitRect(contentSize: CGSize(width: 1000, height: 4000), in: bounds)
                == CGRect(x: 100, y: 0, width: 200, height: 800))
        #expect(Rules.aspectFitRect(contentSize: .zero, in: bounds) == .zero)
    }
}
