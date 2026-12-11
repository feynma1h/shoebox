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
    /// The narrowest the picture's side can be with its part of the toolbar out of the overflow
    /// menu (`EditorPhotoBarProbe`), measured as the editor opens.
    fileprivate var pictureWidth: CGFloat = 0
    /// The panel's width, measured once it shows and kept for the next editor (the window then
    /// grows to the whole minimum at once). The widest while an editor is open, so a squeezed
    /// panel can't lower the minimum and move the window again.
    fileprivate var panelWidth: CGFloat = 0
    /// The window is as wide as the editor needs, so the panel may show. Shown in a narrower
    /// window, the panel and the window growing to fit it went round AppKit's layout without end.
    fileprivate var isWideEnough = false
    /// The minimum width on the window's content while editing: set only once the window is that
    /// wide, so it never makes the window grow in the middle of a layout.
    fileprivate var minimumWidth: CGFloat?

    fileprivate func needPicture(width: CGFloat) {
        if width > pictureWidth { pictureWidth = width }
    }

    #if os(macOS)
    /// The window the host is in.
    @ObservationIgnored fileprivate weak var window: NSWindow?
    /// The window's width before the editor widened it, to give back when it closes.
    @ObservationIgnored fileprivate var widenedFrom: CGFloat?

    /// Call just before the editor goes, in the frame the viewer takes its place: the window gets
    /// back the width it had before the editor widened it (unless the reader has resized it since),
    /// as Photos for Mac's does, so the viewer shows the photo exactly where the closing move put
    /// it.
    func editorWillClose() {
        let minimum = minimumWidth
        isWideEnough = false
        minimumWidth = nil
        defer { widenedFrom = nil }
        // Still at the minimum (the window rounds it to whole points), not resized since.
        guard let window, let content = window.contentView, let width = widenedFrom, let minimum,
              abs(content.bounds.width - minimum) < 1 else { return }
        // The editor's minimum is still the window's until SwiftUI lays out again.
        window.contentMinSize.width = min(window.contentMinSize.width, width)
        var frame = window.frame
        frame.size.width -= content.bounds.width - width
        window.setFrame(frame, display: true)
    }
    #endif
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

    /// As Photos for Mac does when its editor opens: the window grows (to the right, so the
    /// viewer's photo stays where it was for the editor's opening move) to what the editor needs,
    /// the picture's side and the panel, before the panel may show. The panel's width is known
    /// once it has shown (and kept for the next editor), so the first time the window grows for
    /// the picture's side, then again for the panel. A window that can't grow that far (against
    /// the screen's edge) keeps the panel back.
    private func fit() {
        let slot = slot
        guard slot.content != nil else {
            slot.isWideEnough = false
            slot.minimumWidth = nil
            return
        }
        guard slot.pictureWidth > 0 else { return }
        let needed = slot.pictureWidth + slot.panelWidth
        // After this layout pass, outside any layout.
        Task { @MainActor in
            guard slot.content != nil, let window = slot.window, let content = window.contentView else { return }
            let shortfall = needed - content.bounds.width
            if shortfall > 0 {
                if slot.widenedFrom == nil { slot.widenedFrom = content.bounds.width }
                var frame = window.frame
                frame.size.width += shortfall
                window.setFrame(frame, display: true)
            }
            let fits = content.bounds.width >= needed
            slot.isWideEnough = fits
            slot.minimumWidth = fits ? needed : nil
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.editorPanelSlot, slot)
            .inspector(isPresented: Binding(get: { slot.isPresented && slot.isWideEnough },
                                            set: { slot.isPresented = $0 })) {
                EditorPanelContent(slot: slot)
            }
            // While editing, on the window's whole content, panel included (the window keeps to its
            // content's minimum size).
            .frame(minWidth: slot.minimumWidth)
            .background { EditorWindowReader { slot.window = $0 } }
            .onChange(of: [slot.content != nil ? 1 : 0, slot.pictureWidth, slot.panelWidth]) { fit() }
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
                    if width > slot.panelWidth { slot.panelWidth = width }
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
                slot?.pictureWidth = 0
            }
    }
}

/// The window a view is in, once it is in one. Only reads it.
private struct EditorWindowReader: NSViewRepresentable {
    let report: (NSWindow?) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.report = report
        report(view.window)
    }

    final class Reader: NSView {
        var report: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report?(window)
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

