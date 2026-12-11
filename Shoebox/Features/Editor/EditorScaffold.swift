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
///   grouped controls running the window's full height (`editorPanelHost`), and the mode switch
///   is in the toolbar over the picture.
struct EditorScaffold<Picture: View, Panel: View, Column: View, Bottom: View, Modes: View>: View {
    let isRegular: Bool
    /// The Mac's mode names, for the room its part of the toolbar needs (`EditorPhotoBarProbe`).
    var modeTitles: [String] = []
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
    @Environment(\.editorPanelSlot) private var panelSlot

    private var regular: some View {
        pictureAndBottom
            .background(page.ignoresSafeArea())
            .background {
                EditorPhotoBarProbe(modeTitles: modeTitles) { panelSlot?.needPicture(width: $0) }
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
/// with its own part of the window toolbar on top (the tools' capsule and Done; see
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
    /// The panel's widest while the editor is open (the inspector keeps its own width until a
    /// narrow window squeezes it, which mustn't lower the window's minimum and move it again).
    fileprivate var width: CGFloat = 0
    /// The narrowest the picture's side can be with its part of the toolbar out of the overflow
    /// menu (`EditorPhotoBarProbe`).
    fileprivate var pictureWidth: CGFloat = 0

    fileprivate func needPicture(width: CGFloat) {
        if width > pictureWidth { pictureWidth = width }
    }

    /// As Photos for Mac does while editing (it grows its window from 750 to 820 pt when its
    /// editor opens): the window's content can't be narrower than the picture's side and the
    /// panel need. A panel squeezed by a window too narrow for it also sent AppKit round its
    /// constraint passes for good. nil while no editor is open.
    fileprivate var minimumWidth: CGFloat? {
        guard content != nil, pictureWidth > 0, width > 0 else { return nil }
        return pictureWidth + width
    }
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
            // On the window's whole content, panel included: the window keeps to its content's
            // minimum size (`windowResizability(.contentMinSize)`) and grows to it.
            .frame(minWidth: slot.minimumWidth)
    }
}

/// The panel in the host. A view of its own, whose only input is the slot, so it is drawn again
/// only when the slot changes or what the panel reads does, not each time the window's root
/// is: drawing it builds the panel's toolbar items afresh, and the bar then updates the root.
private struct EditorPanelContent: View {
    let slot: EditorPanelSlot

    var body: some View {
        if let content = slot.content {
            content()
                // As the scaffold's own controls.
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > slot.width { slot.width = width }
                }
        } else {
            // Never empty: an empty inspector sent AppKit round its constraint passes for good.
            Color.clear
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
                slot?.pictureWidth = 0
            }
    }
}

/// What the photo's part of the Mac toolbar needs, worked out as the editor opens from off-screen
/// stand-ins rather than the bar's own items: in a narrow window those start in the overflow
/// menu, where they can't be measured until the window has grown, and the room they're given
/// changes with the window, which would feed back into the window's minimum. Revert at the leading
/// edge after the window's buttons, with the system spacing twice before it (as the bar places it)
/// and once after, mirrored on the other side so the mode switch can stay centred between them.
private struct EditorPhotoBarProbe: View {
    let modeTitles: [String]
    let report: (CGFloat) -> Void

    @State private var revert: CGFloat = 0
    @State private var modes: CGFloat = 0
    @State private var windowButtons: CGFloat = 0

    var body: some View {
        ZStack {
            EditorRevertButton {}
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { revert = $0 }
            // At the extra-large size: a little wider than the bar draws it (it sizes its own
            // segments), so the room errs on the generous side, never into the overflow menu.
            Picker("Mode", selection: .constant(0)) {
                ForEach(modeTitles.indices, id: \.self) { Text(modeTitles[$0]).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.extraLarge)
            .fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { modes = $0 }
            EditorWindowButtonsEdge { windowButtons = $0 }
        }
        // Unseen, but still made: a hidden view's AppKit view never joins the window.
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: [revert, modes, windowButtons], initial: true) {
            guard revert > 0, modes > 0, windowButtons > 0 else { return }
            let spacing = ViewSpacing().distance(to: ViewSpacing(), along: .horizontal)
            // Twice the spacing before Revert, once after it.
            let leading = windowButtons + 2 * spacing + revert + spacing
            report(2 * leading + modes)
        }
    }
}

/// Where the window's close, minimise and zoom buttons end, from the window's leading edge.
private struct EditorWindowButtonsEdge: NSViewRepresentable {
    let report: (CGFloat) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.report = report
    }

    /// Reads the window once it is in one; never changes it.
    final class Reader: NSView {
        var report: ((CGFloat) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // After this layout pass, once the window has its title bar.
            Task { @MainActor [weak self] in
                guard let self, let zoom = window?.standardWindowButton(.zoomButton), let bar = zoom.superview else { return }
                report?(bar.convert(zoom.frame, to: nil).maxX)
            }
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

