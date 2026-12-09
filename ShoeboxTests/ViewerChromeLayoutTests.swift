import CoreGraphics
import Foundation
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
        #expect(portrait.videoControlsSpan(aspectRatio: 9.0 / 16) == (28, 346))
    }

    @Test func landscapeKeepsEveryActionOnTop() {
        #expect(landscape.topRowMinY == 24 && landscape.topRowMaxY == 68)
        #expect(landscape.topBandHeight == 78)
        #expect(landscape.buttonRowMaxY == nil && landscape.bottomBandMinY == nil)
        #expect(landscape.bottomBandHeight == 0)
        #expect(landscape.filmstripMinY == 344 && landscape.filmstripMaxY == 374)
        #expect(landscape.videoControlsMinY == 276 && landscape.videoControlsMaxY == 324)
        #expect(landscape.topRowSideMargin == 38)
        #expect(landscape.videoControlsSpan(aspectRatio: 9.0 / 16) == (90, 694))
    }

    /// 11-inch iPad Pro, 834 × 1210 pt, measured the same way.
    @Test func iPadMatchesPhotos() {
        let portrait = ViewerChromeLayout(size: CGSize(width: 834, height: 1210),
                                          safeArea: .init(top: 32, leading: 0, bottom: 20, trailing: 0),
                                          actionsOnTop: true, isPad: true)
        #expect(portrait.topRowMinY == 32 && portrait.topBandHeight == 86)
        #expect(portrait.bottomBandMinY == nil)
        #expect(portrait.topRowSideMargin == 10)
        #expect(portrait.filmstripMinY == 1152 && portrait.filmstripMaxY == 1182)
        #expect(portrait.videoControlsMinY == 1063 && portrait.videoControlsMaxY == 1111)
        // A 9:16 video is 680 pt wide here: the controls stop at 612 pt.
        #expect(portrait.videoControlsSpan(aspectRatio: 9.0 / 16) == (111, 612))

        let landscape = ViewerChromeLayout(size: CGSize(width: 1210, height: 834),
                                           safeArea: .init(top: 32, leading: 0, bottom: 20, trailing: 0),
                                           actionsOnTop: true, isPad: true)
        #expect(landscape.filmstripMaxY == 806 && landscape.videoControlsMaxY == 735)
        // A 9:16 video is 469 pt wide here: the controls keep 28 pt inside it.
        let span = landscape.videoControlsSpan(aspectRatio: 9.0 / 16)
        #expect(abs(span.width - 413.1) < 0.1 && abs(span.minX - 398.4) < 0.1)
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

    @Test func menuEntriesCompareByWhatTheyShow() {
        let item = MediaItem(sourceID: UUID(), relativePath: "a.jpg", kind: .photo, fileSize: 1, date: .now, modificationDate: .now)
        let copy = ViewerAction(id: "copy", title: "Copy", systemImage: "doc.on.doc") { _ in }
        // The presenter hands over new closures on every redraw: the menu must not change.
        let copyAgain = ViewerAction(id: "copy", title: "Copy", systemImage: "doc.on.doc") { _ in }
        #expect(ViewerMenuEntry.entries(for: [copy], item: item) == ViewerMenuEntry.entries(for: [copyAgain], item: item))
        // What the menu shows does change it.
        let disabled = ViewerAction(id: "copy", title: "Copy", systemImage: "doc.on.doc", isEnabled: { _ in false }) { _ in }
        #expect(ViewerMenuEntry.entries(for: [copy], item: item) != ViewerMenuEntry.entries(for: [disabled], item: item))
        #expect(ViewerMenuEntry.entries(for: [copy], item: nil).isEmpty)
    }

    /// The Info card on iPad, against Photos on an 11-inch iPad Air (820 × 1180 pt): x 425–800
    /// and top 131 in portrait, x 785–1160 in landscape.
    @Test func iPadInfoCardMatchesPhotos() {
        let portrait = ViewerChromeLayout(size: CGSize(width: 820, height: 1180),
                                          safeArea: .init(top: 32, leading: 0, bottom: 20, trailing: 0),
                                          actionsOnTop: true, isPad: true)
        #expect(portrait.infoCardFrame.minX == 425 && portrait.infoCardFrame.maxX == 800)
        #expect(portrait.infoCardFrame.minY == 131)
        // It may grow down to 20 pt above the filmstrip (1122 here).
        #expect(portrait.filmstripMinY == 1122 && portrait.infoCardFrame.maxY == 1102)

        let landscape = ViewerChromeLayout(size: CGSize(width: 1180, height: 820),
                                           safeArea: .init(top: 32, leading: 0, bottom: 20, trailing: 0),
                                           actionsOnTop: true, isPad: true)
        #expect(landscape.infoCardFrame.minX == 785 && landscape.infoCardFrame.maxX == 1160)
        #expect(landscape.infoCardFrame.minY == 131)

        // A window narrower than the card and its margins gives it what is left.
        let narrow = ViewerChromeLayout(size: CGSize(width: 400, height: 900),
                                        safeArea: .init(top: 32, leading: 0, bottom: 20, trailing: 0),
                                        actionsOnTop: true, isPad: true)
        #expect(narrow.infoCardFrame.minX == 20 && narrow.infoCardFrame.width == 360)
    }
}
