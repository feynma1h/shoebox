import SwiftUI

/// The editors' one layout, for the photo and video editors on every device. The size class
/// decides the arrangement:
/// - compact (iPhone, narrow iPad windows): the picture over the tab's controls, which run
///   along the bottom (`panel`), with the mode picker in the bottom bar;
/// - regular (full-width iPad, the Mac): the picture, with anything that belongs under it
///   (`bottom`, the Video tab's trim bar), and the tab's controls in a column beside it
///   (`column`), always shown, as in Photos. On iPad the mode switch (`modes`) stands at the
///   other side of the picture, as Photos for iPad's does, and the column is a slim strip as
///   wide as its controls (`EditorPanel` lays every tab out to the same width, so changing tabs
///   never moves the picture); on the Mac the column is the inspector, a sidebar of grouped
///   controls, and the mode switch is in the toolbar.
struct EditorScaffold<Picture: View, Panel: View, Column: View, Bottom: View, Modes: View>: View {
    let isRegular: Bool
    /// Whether the Mac's inspector shows: it slides in as the photo moves from the viewer to its
    /// place (see `PhotoEditorView`). On iPad the column always shows.
    var showsColumn: Binding<Bool> = .constant(true)
    /// The Crop page (grey); plain again while a crop handle is dragged.
    let cropping: Bool
    @ViewBuilder var picture: Picture
    @ViewBuilder var panel: Panel
    @ViewBuilder var column: Column
    @ViewBuilder var bottom: Bottom
    /// iPad's mode switch (`EditorModePill`), beside the picture's leading edge.
    @ViewBuilder var modes: Modes

    private var page: some View { EditorStyle.page(cropping: cropping) }

    var body: some View {
        Group {
            if isRegular {
                regular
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

    private var pictureAndBottom: some View {
        VStack(spacing: 0) {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottom
        }
        .padding()
    }

    #if os(macOS)
    private var regular: some View {
        pictureAndBottom
            // Inside the inspector, which gives the main column a background of its own.
            .background(page.ignoresSafeArea())
            .inspector(isPresented: showsColumn) {
                column
            }
    }
    #else
    private var regular: some View {
        HStack(spacing: 0) {
            // Each side is as wide as its content; the picture takes the rest.
            modes
                .padding([.vertical, .leading])
            pictureAndBottom
            column
                .padding([.vertical, .trailing])
        }
        .background(page.ignoresSafeArea())
    }
    #endif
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
