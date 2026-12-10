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
///   never moves the picture). On the Mac the column isn't here: it is the inspector, a panel of
///   grouped controls running the window's full height (`editorInspector`), and the mode switch
///   is in the toolbar over the picture.
struct EditorScaffold<Picture: View, Panel: View, Column: View, Bottom: View, Modes: View>: View {
    let isRegular: Bool
    /// The Mac: the narrowest the picture's side can be, so its part of the toolbar keeps its
    /// items out of the overflow menu (`EditorPhotoBar`). While the editor is open the window
    /// can't be made narrower than that and the panel (`EditorWindowMinimum`).
    var minPictureWidth: CGFloat? = nil
    /// The Crop page (grey); plain again while a crop handle is dragged.
    let cropping: Bool
    @ViewBuilder var picture: Picture
    @ViewBuilder var panel: Panel
    @ViewBuilder var column: Column
    @ViewBuilder var bottom: Bottom
    /// iPad's mode switch (`EditorModePill`), beside the picture's leading edge.
    @ViewBuilder var modes: Modes

    private var page: some View { EditorStyle.page(cropping: cropping) }
    #if os(macOS)
    /// The panel beside the picture, whose width the window's minimum includes.
    @Environment(\.editorPanelSlot) private var panelSlot
    #endif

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
            .background(page.ignoresSafeArea())
            .background {
                if let minPictureWidth, let panel = panelSlot?.width, panel > 0 {
                    EditorWindowMinimum(width: minPictureWidth + panel)
                }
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

/// The Mac editor's panel, as Photos for Mac's: an inspector running the window's full height,
/// with its own part of the window toolbar on top (Revert, the tools' capsule and Done; see
/// `EditorToolbarPart.panel`).
///
/// AppKit gives an inspector the full height, and a toolbar section of its own, only when it
/// belongs to the window's split view; one inside the detail column, where the editor is, stays
/// under the window's single toolbar band. So the window's root holds the inspector
/// (`editorPanelHost`), and the open editor hands it its panel (`editorPanel`).
@MainActor @Observable
final class EditorPanelSlot {
    /// Whether the panel shows. The editor sets it in its own animation: the panel slides in as
    /// the photo moves from the viewer to its place, and out as it moves back.
    var isPresented = false
    /// The open editor's panel, toolbar included; nil while no editor is open.
    fileprivate var content: (() -> AnyView)?
    /// The panel's width as laid out (the inspector keeps its own, whatever the window's).
    fileprivate(set) var width: CGFloat = 0
}

extension EnvironmentValues {
    /// Set by `editorPanelHost`; nil where there is no host.
    @Entry var editorPanelSlot: EditorPanelSlot? = nil
}

#if os(macOS)
extension View {
    /// Holds the Mac editor's panel. Apply it to the window's split view (`RootView`), or to the
    /// root of a window without one; it shows nothing while no editor is open.
    func editorPanelHost() -> some View {
        modifier(EditorPanelHost())
    }

    /// The open editor's panel, given to the window's `editorPanelHost`. `content` is called
    /// when the host draws: what it reads from observable models keeps it current; anything else
    /// it reads goes in `refresh`, which hands the host a fresh panel when it changes.
    func editorPanel(refresh: some Equatable, @ViewBuilder content: @escaping () -> some View) -> some View {
        modifier(EditorPanelProvider(refresh: refresh, panel: { AnyView(content()) }))
    }
}

private struct EditorPanelHost: ViewModifier {
    @State private var slot = EditorPanelSlot()

    func body(content: Content) -> some View {
        content
            .environment(\.editorPanelSlot, slot)
            .inspector(isPresented: Bindable(slot).isPresented) {
                EditorPanelContent(slot: slot)
            }
    }
}

/// The panel in the host. A view of its own, whose only input is the slot, so it is drawn again
/// only when the slot changes or what the panel reads does, not each time the window's root
/// is: drawing it builds the panel's toolbar items afresh, and the bar then updates the root.
private struct EditorPanelContent: View {
    let slot: EditorPanelSlot

    var body: some View {
        Group {
            if let content = slot.content {
                content()
            } else {
                // Never empty: an empty inspector sent AppKit round its constraint passes for good.
                Color.clear
            }
        }
            // As the scaffold's own controls.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                if slot.width != width { slot.width = width }
            }
    }
}

private struct EditorPanelProvider<Refresh: Equatable>: ViewModifier {
    let refresh: Refresh
    let panel: () -> AnyView
    @Environment(\.editorPanelSlot) private var slot

    func body(content: Content) -> some View {
        content
            .onChange(of: refresh, initial: true) { slot?.content = panel }
            .onDisappear {
                slot?.content = nil
                slot?.isPresented = false
                slot?.width = 0
            }
    }
}
#endif

#if os(macOS)
import AppKit

/// As Photos for Mac does while editing: the window can't be made narrower than the picture's side
/// needs for its part of the toolbar plus the panel, and grows to that when it opens narrower.
/// The window's own minimum comes back when the editor closes.
///
/// It sets the window's minimum itself: a minimum width on the picture in SwiftUI fought the
/// full-height panel (AppKit gave up after endless constraint passes).
private struct EditorWindowMinimum: NSViewRepresentable {
    /// The narrowest the window's content can be: the picture's side and the panel.
    let width: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let width = width
        let coordinator = context.coordinator
        // After this layout pass, once the view is in the window.
        Task { @MainActor in coordinator.apply(width: width, from: view) }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.restore()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        private weak var window: NSWindow?
        private var original: NSSize?
        /// The most asked for while the editor is open: a window squeezed below it squeezes the
        /// panel too, which would ask for less, then more again as the window grows.
        private var widest: CGFloat = 0

        func apply(width: CGFloat, from view: NSView) {
            guard let window = view.window, let content = window.contentView else { return }
            if self.window == nil {
                self.window = window
                original = window.contentMinSize
            }
            widest = max(widest, width)
            let needed = widest
            let minimum = max(original?.width ?? 0, needed)
            // Setting it, even to the same value, lays the window's constraints out again.
            guard window.contentMinSize.width != minimum else { return }
            window.contentMinSize.width = minimum
            let shortfall = needed - content.bounds.width
            if shortfall > 0 {
                var frame = window.frame
                frame.size.width += shortfall
                window.setFrame(frame, display: true)
            }
        }

        func restore() {
            if let window, let original { window.contentMinSize = original }
        }
    }
}
#endif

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
