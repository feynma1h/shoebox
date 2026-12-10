import SwiftUI

/// The editors' one layout, for the photo and video editors on every device. The size class
/// decides the arrangement:
/// - compact (iPhone, narrow iPad windows): the picture over the tab's controls, which run
///   along the bottom (`panel`), with the mode picker in the bottom bar;
/// - regular (full-width iPad, the Mac): the picture, with anything that belongs under it
///   (`bottom`, the Video tab's trim bar), and the tab's controls in the inspector column
///   beside it (`column`), which the top bar can hide.
struct EditorScaffold<Picture: View, Panel: View, Column: View, Bottom: View>: View {
    let isRegular: Bool
    /// Whether the column shows (regular only).
    @Binding var showsColumn: Bool
    /// The Crop page (grey); plain again while a crop handle is dragged.
    let cropping: Bool
    @ViewBuilder var picture: Picture
    @ViewBuilder var panel: Panel
    @ViewBuilder var column: Column
    @ViewBuilder var bottom: Bottom

    private var page: some View { EditorStyle.page(cropping: cropping) }

    var body: some View {
        Group {
            if isRegular {
                VStack(spacing: 0) {
                    picture
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    bottom
                }
                .padding()
                // Inside the inspector, which gives the main column a background of its own.
                .background(page.ignoresSafeArea())
                .inspector(isPresented: $showsColumn) {
                    column
                }
            } else {
                VStack(spacing: 0) {
                    picture
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    panel
                        .padding(.vertical)
                }
                .background(page.ignoresSafeArea())
            }
        }
        // The controls and the marks on the picture grow with the reader's text size, but stop at
        // the first accessibility size (as the bars around them do), so the picture keeps most of
        // the screen.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// Room around the picture, shared by the photo and video editors. The canvas keeps its
/// size in every mode, so only the picture moves when the mode changes.
enum EditorLayout {
    /// Outside Crop the picture fills its area.
    static let insets = EdgeInsets()
    /// In Crop, half a handle's grab all round, so the handles can be taken hold of.
    static var cropInsets: EdgeInsets {
        let half = Metrics.Editor.Gesture.handleGrab / 2
        return EdgeInsets(top: half, leading: half, bottom: half, trailing: half)
    }

}
