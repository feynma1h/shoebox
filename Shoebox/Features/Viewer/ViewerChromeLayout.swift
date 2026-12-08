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
/// Landscape iPhone (and iPad, unverified): every action moves into the top row, so
/// there is only a top band (0–78 pt); the filmstrip sits 28 pt above the bottom edge.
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
    var topRowSideMargin: CGFloat { max(16, max(safeArea.leading, safeArea.trailing) - 24) }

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
    var videoControlsMaxY: CGFloat { filmstripMinY - Self.videoControlsGap }
    var videoControlsMinY: CGFloat { videoControlsMaxY - Self.videoControlsHeight }

    var buttonRowInsets: (leading: CGFloat, trailing: CGFloat) {
        (safeArea.leading + Self.sideMargin, safeArea.trailing + Self.sideMargin)
    }
    var videoControlsInsets: (leading: CGFloat, trailing: CGFloat) { buttonRowInsets }
}
