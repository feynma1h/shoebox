import CoreGraphics
import Testing
@testable import Shoebox

/// The viewer's bands and controls against Photos on iOS 27 (iPhone 17 Pro, 402 × 874 pt,
/// Reduce Transparency on), measured from screenshots.
struct ViewerChromeLayoutTests {
    private let portrait = ViewerChromeLayout(size: CGSize(width: 402, height: 874),
                                              safeArea: .init(top: 62, leading: 0, bottom: 34, trailing: 0),
                                              actionsOnTop: false)
    private let landscape = ViewerChromeLayout(size: CGSize(width: 874, height: 402),
                                               safeArea: .init(top: 0, leading: 62, bottom: 21, trailing: 62),
                                               actionsOnTop: true)

    @Test func portraitMatchesPhotos() {
        #expect(portrait.topRowMinY == 62 && portrait.topRowMaxY == 106)
        #expect(portrait.topBandHeight == 116)
        #expect(portrait.buttonRowMaxY == 846)
        #expect(portrait.bottomBandMinY == 788)
        #expect(portrait.bottomBandHeight == 86)
        #expect(portrait.filmstripMinY == 750 && portrait.filmstripMaxY == 780)
        #expect(portrait.videoControlsMinY == 682 && portrait.videoControlsMaxY == 730)
        #expect(portrait.topRowSideMargin == 16)
        #expect(portrait.buttonRowInsets == (28, 28))
    }

    @Test func landscapeKeepsEveryActionOnTop() {
        #expect(landscape.topRowMinY == 24 && landscape.topRowMaxY == 68)
        #expect(landscape.topBandHeight == 78)
        #expect(landscape.buttonRowMaxY == nil && landscape.bottomBandMinY == nil)
        #expect(landscape.bottomBandHeight == 0)
        #expect(landscape.filmstripMinY == 344 && landscape.filmstripMaxY == 374)
        #expect(landscape.videoControlsMinY == 276 && landscape.videoControlsMaxY == 324)
        #expect(landscape.topRowSideMargin == 38)
        #expect(landscape.videoControlsInsets == (90, 90))
    }

    @Test func nineBySixteenMediaIsBarelyCovered() {
        // A 9:16 photo fitted to the portrait screen runs from 79.7 to 794.3 pt: the
        // bands cover a strip at each end, as in Photos, and the media is not refitted.
        let fittedHeight = 402 * 16.0 / 9
        let top = (874 - fittedHeight) / 2
        #expect(portrait.topBandHeight - top < 37)
        #expect(top + fittedHeight - portrait.bottomBandMinY! < 7)
    }

    @Test func actionsMoveOnTopInLandscapeAndOnIPad() {
        #expect(!ViewerChromeLayout.actionsOnTop(regularWidth: false, compactHeight: false))
        #expect(ViewerChromeLayout.actionsOnTop(regularWidth: false, compactHeight: true))
        #expect(ViewerChromeLayout.actionsOnTop(regularWidth: true, compactHeight: false))
    }
}
