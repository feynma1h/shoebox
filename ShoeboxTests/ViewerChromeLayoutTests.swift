import CoreGraphics
import Foundation
import Testing
@testable import Shoebox

/// The viewer's chrome is measured from the views, not laid out from constants: these check
/// how the measured pieces relate, whatever their sizes.
struct ViewerChromeLayoutTests {
    /// A portrait phone-like viewer: a top bar and a bottom bar inside the safe area, and
    /// floating controls sitting on top of the bottom bar.
    private func layout(bounds: CGRect = CGRect(x: 0, y: 0, width: 400, height: 900),
                        safeInsets: (top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) = (110, 0, 90, 0),
                        controlsHeight: CGFloat? = 80) -> ViewerChromeLayout {
        let safe = CGRect(x: bounds.minX + safeInsets.leading, y: bounds.minY + safeInsets.top,
                          width: bounds.width - safeInsets.leading - safeInsets.trailing,
                          height: bounds.height - safeInsets.top - safeInsets.bottom)
        let controls = controlsHeight.map {
            CGRect(x: safe.minX, y: safe.maxY - $0, width: safe.width, height: $0)
        }
        return ViewerChromeLayout(bounds: bounds, safeFrame: safe, floatingControls: controls)
    }

    @Test func safeAreaIsTheGapBetweenTheViewerAndItsSafeFrame() {
        let layout = layout(safeInsets: (110, 20, 90, 30))
        #expect(layout.safeArea == .init(top: 110, leading: 20, bottom: 90, trailing: 30))
        // A safe frame running past the viewer (rounding) never gives negative insets.
        let odd = ViewerChromeLayout(bounds: CGRect(x: 0, y: 0, width: 100, height: 100),
                                     safeFrame: CGRect(x: -1, y: -1, width: 102, height: 102))
        #expect(odd.safeArea == .init())
    }

    @Test func coverReachesAboveTheFloatingControls() {
        let layout = layout()
        let controls = layout.floatingControls!
        // The filmstrip and video controls sit above the bottom bar, so they decide the bottom.
        #expect(controls.maxY <= layout.safeFrame.maxY)
        #expect(layout.covered.bottom == layout.bounds.maxY - controls.minY)
        #expect(layout.covered.bottom > layout.safeArea.bottom)
        // The other edges are the safe area's.
        #expect(layout.covered.top == layout.safeArea.top)
        #expect(layout.covered.leading == layout.safeArea.leading)
        #expect(layout.covered.trailing == layout.safeArea.trailing)
    }

    @Test func coverNeverLeavesTheSafeArea() {
        // With no floating controls (chrome hidden), or empty ones, the bars still count.
        for layout in [layout(controlsHeight: nil), layout(controlsHeight: 0)] {
            #expect(layout.covered == layout.safeArea)
        }
        // Controls lower than the bottom bar's top (an odd measurement) do not shrink it.
        var low = layout()
        low.floatingControls = CGRect(x: 0, y: low.bounds.maxY - 10, width: 400, height: 10)
        #expect(low.covered.bottom == low.safeArea.bottom)
    }

    @Test func coverGrowsWithTheControls() {
        // A video adds its controls above the filmstrip: more of the bottom is covered.
        let photo = layout(controlsHeight: 60)
        let video = layout(controlsHeight: 140)
        #expect(video.covered.bottom > photo.covered.bottom)
        #expect(video.covered.top == photo.covered.top)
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
}
