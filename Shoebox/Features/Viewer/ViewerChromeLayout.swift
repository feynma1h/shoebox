import CoreGraphics

/// Where the iOS viewer's controls and the solid bands behind them go, measured from
/// Photos on iOS 27 (iPhone 17 Pro, 402 × 874 pt) with Reduce Transparency on, which is
/// when Photos draws its bands. All values are in the full-screen space, safe area
/// included; the media underneath keeps its full-screen fit and is simply covered.
///
/// Portrait iPhone: the top row sits at the top of the safe area, the button row 28 pt
/// above the bottom edge. Each band reaches 10 pt past its row towards the media
/// (0–116 and 788–874 pt). The filmstrip (30 pt) and the video controls (48 pt) float
/// over the media just above the bottom band.
///
/// Landscape iPhone and iPad: every action moves into the top row, so there is only a
/// top band (0–78 pt on the iPhone, 0–86 pt on an 11-inch iPad Pro); the filmstrip sits
/// 28 pt above the bottom edge. On iPad the top row keeps 10 pt from the sides, and the
/// video controls sit 41 pt above the filmstrip, 28 pt in from the video's own edges and
/// no wider than 612 pt.
nonisolated struct ViewerChromeLayout: Equatable, Sendable {
    struct Insets: Equatable, Sendable {
        var top: CGFloat = 0
        var leading: CGFloat = 0
        var bottom: CGFloat = 0
        var trailing: CGFloat = 0
    }

    /// The whole screen (or window), safe area included.
    var size: CGSize
    var safeArea: Insets
    /// Every action in the top row, none at the bottom: landscape iPhone, and iPad.
    var actionsOnTop: Bool
    /// Running on an iPad, where Photos spaces a few things differently.
    var isPad = false

    static let topRowHeight: CGFloat = 44
    static let buttonRowHeight: CGFloat = 48
    static let filmstripHeight: CGFloat = 30
    static let videoControlsHeight: CGFloat = 48
    /// How far a band reaches past its row towards the media.
    static let bandOverhang: CGFloat = 10
    /// Clear space between the filmstrip and the bottom band.
    static let filmstripGap: CGFloat = 8
    /// Clear space between the video controls and the filmstrip.
    static let videoControlsGap: CGFloat = 20
    static let padVideoControlsGap: CGFloat = 41
    /// The widest the video controls get on iPad.
    static let padVideoControlsMaxWidth: CGFloat = 612
    /// The widest they get on iPhone (landscape).
    static let videoControlsMaxWidth: CGFloat = 700
    /// The lowest control's distance from the bottom edge.
    static let bottomMargin: CGFloat = 28
    /// The top row's distance from the top edge when there is no status bar (landscape).
    static let minimumTopMargin: CGFloat = 24
    /// Side margin of the button row and the video controls, inside the safe area.
    static let sideMargin: CGFloat = 28

    /// Landscape iPhone (compact height) and iPad (regular width) keep every action on top.
    static func actionsOnTop(regularWidth: Bool, compactHeight: Bool) -> Bool {
        regularWidth || compactHeight
    }

    // MARK: Top

    var topRowMinY: CGFloat { max(safeArea.top, Self.minimumTopMargin) }
    var topRowMaxY: CGFloat { topRowMinY + Self.topRowHeight }
    /// The top band runs from the top edge to here.
    var topBandHeight: CGFloat { topRowMaxY + Self.bandOverhang }
    /// The top row's side margin: Photos tucks it into the landscape safe area a little.
    var topRowSideMargin: CGFloat {
        isPad ? 10 : max(16, max(safeArea.leading, safeArea.trailing) - 24)
    }

    // MARK: Bottom

    /// The lowest control's bottom edge: the button row, or the filmstrip with no buttons.
    var bottomControlsMaxY: CGFloat { size.height - max(Self.bottomMargin, safeArea.bottom - 6) }
    var buttonRowMaxY: CGFloat? { actionsOnTop ? nil : bottomControlsMaxY }
    /// The bottom band runs from here to the bottom edge; nil with no button row.
    var bottomBandMinY: CGFloat? {
        buttonRowMaxY.map { $0 - Self.buttonRowHeight - Self.bandOverhang }
    }
    var bottomBandHeight: CGFloat { bottomBandMinY.map { size.height - $0 } ?? 0 }
    var filmstripMaxY: CGFloat { bottomBandMinY.map { $0 - Self.filmstripGap } ?? bottomControlsMaxY }
    var filmstripMinY: CGFloat { filmstripMaxY - Self.filmstripHeight }
    var videoControlsMaxY: CGFloat { filmstripMinY - (isPad ? Self.padVideoControlsGap : Self.videoControlsGap) }
    var videoControlsMinY: CGFloat { videoControlsMaxY - Self.videoControlsHeight }

    // MARK: Info card (iPad)
    //
    // Photos on iPad shows Info in a card over the media rather than beside it, measured on
    // an 11-inch iPad Air (820 × 1180 pt): 375 pt wide, 20 pt in from the trailing edge,
    // its top 55 pt below the top row's bottom edge, as tall as its content. The same in
    // portrait and landscape. The media and the bars stay where they are.

    static let infoCardWidth: CGFloat = 375
    static let infoCardMargin: CGFloat = 20
    static let infoCardTopGap: CGFloat = 55
    /// The card stops this far above the filmstrip; its content scrolls past that.
    static let infoCardBottomGap: CGFloat = 20

    /// Where the card goes, with `height` the tallest it may grow. Narrower windows give it
    /// their width less a margin on each side.
    var infoCardFrame: CGRect {
        let available = size.width - safeArea.leading - safeArea.trailing - 2 * Self.infoCardMargin
        let width = max(0, min(Self.infoCardWidth, available))
        let minY = topRowMaxY + Self.infoCardTopGap
        let maxY = filmstripMinY - Self.infoCardBottomGap
        return CGRect(x: size.width - safeArea.trailing - Self.infoCardMargin - width, y: minY,
                      width: width, height: max(0, maxY - minY))
    }

    var buttonRowInsets: (leading: CGFloat, trailing: CGFloat) {
        (safeArea.leading + Self.sideMargin, safeArea.trailing + Self.sideMargin)
    }
    /// Where the video controls go across the screen, for a video of `aspectRatio`
    /// (width / height) fitted to the whole screen. On iPhone they span the safe area less
    /// the side margins; on iPad they follow the video's own width.
    func videoControlsSpan(aspectRatio: CGFloat?) -> (minX: CGFloat, width: CGFloat) {
        if isPad {
            var mediaWidth = size.width
            if let aspectRatio, aspectRatio > 0 { mediaWidth = min(size.width, size.height * aspectRatio) }
            let width = max(0, min(Self.padVideoControlsMaxWidth, mediaWidth - 2 * Self.sideMargin))
            return ((size.width - width) / 2, width)
        }
        let available = size.width - buttonRowInsets.leading - buttonRowInsets.trailing
        let width = max(0, min(Self.videoControlsMaxWidth, available))
        return (buttonRowInsets.leading + (available - width) / 2, width)
    }
}
