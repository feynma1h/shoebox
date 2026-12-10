import CoreGraphics

/// Where the iOS viewer's controls are, as measured from the views themselves: nothing here
/// is a fixed size.
///
/// The top and bottom bars are system toolbars, so the safe area already runs inside them
/// (and inside the status bar and the home indicator). The filmstrip and the video controls
/// float over the media at the bottom of that safe area. The media itself ignores the safe
/// area and keeps its full-screen fit; the controls simply cover its edges.
///
/// All frames are in the same space (the window's), so the Live Text button, which lives
/// inside the pages, can work out how much of each edge the controls take.
nonisolated struct ViewerChromeLayout: Equatable, Sendable {
    struct Insets: Equatable, Sendable {
        var top: CGFloat = 0
        var leading: CGFloat = 0
        var bottom: CGFloat = 0
        var trailing: CGFloat = 0
    }

    /// The whole viewer, safe area included.
    var bounds: CGRect
    /// The part of it the bars and the system leave free: the safe area.
    var safeFrame: CGRect
    /// The floating controls (filmstrip, video controls) with the space kept around them;
    /// nil when none are on screen.
    var floatingControls: CGRect?

    /// Landscape iPhone (compact height) and iPad (regular width) keep every action in the
    /// top bar; a portrait iPhone has a bottom bar too.
    static func actionsOnTop(regularWidth: Bool, compactHeight: Bool) -> Bool {
        regularWidth || compactHeight
    }

    /// The safe area's insets from the viewer's edges (each at least 0).
    var safeArea: Insets {
        Insets(top: max(0, safeFrame.minY - bounds.minY),
               leading: max(0, safeFrame.minX - bounds.minX),
               bottom: max(0, bounds.maxY - safeFrame.maxY),
               trailing: max(0, bounds.maxX - safeFrame.maxX))
    }

    /// How much of each edge the chrome covers: the bars and the system areas, and at the
    /// bottom whichever reaches higher, the bottom bar or the floating controls.
    var covered: Insets {
        var insets = safeArea
        if let floatingControls, !floatingControls.isNull, floatingControls.height > 0 {
            insets.bottom = max(insets.bottom, bounds.maxY - floatingControls.minY)
        }
        return insets
    }
}
