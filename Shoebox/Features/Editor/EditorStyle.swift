import SwiftUI

/// Colours of the editors, which follow the system appearance as Photos' editor does:
/// a light page with dark controls in light mode, dark with light controls in dark.
/// Marks drawn on the page use the primary style.
enum EditorStyle {
    /// Around the photo or video.
    static var background: Color {
        #if os(macOS)
        // As in Photos for Mac, which edits on black in its dark appearance.
        Color.black
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    /// The page in Crop: a grouped background, so the crop box and its marks stand out from
    /// the picture as they do on Photos' grey Crop page.
    static var cropBackground: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }

    /// The page behind the editor: `cropBackground` in Crop, `background` otherwise (and
    /// while a crop handle is dragged). Only the colour changes, so it fades in step with
    /// the zoom into or out of Crop.
    static func page(cropping: Bool) -> some View {
        Rectangle().fill(cropping ? cropBackground : background)
    }

    /// Outside the crop box: hidden under the Crop page at rest, and seen through the
    /// page colour while a handle is dragged (as Photos does).
    static func cropDimming(dragging: Bool) -> AnyShapeStyle {
        dragging ? AnyShapeStyle(background.secondary) : AnyShapeStyle(cropBackground)
    }
}

/// The sizes the custom-drawn controls share, scaled with the reader's text size. Everything
/// else in those controls is worked out from these (see `Metrics.Editor.Scaled`).
struct EditorMetrics: DynamicProperty {
    @ScaledMetric(relativeTo: .body) var control = Metrics.Editor.Scaled.control
    @ScaledMetric(relativeTo: .body) var tick = Metrics.Editor.Scaled.tick
    @ScaledMetric(relativeTo: .body) var mark = Metrics.Editor.Scaled.mark

    /// The picked filter tile's rim, and its shadow's radius.
    var rim: CGFloat { Self.rim(mark: mark) }
    var overhang: CGFloat { Self.overhang(mark: mark) }
    var row: CGFloat { Self.row(control: control, mark: mark) }
    var ruler: CGFloat { Self.ruler(tick: tick) }

    static func rim(mark: CGFloat) -> CGFloat { mark }
    /// Room around a strip of filter tiles for the picked tile's rim and shadow (a shadow fades
    /// out over about twice its radius) and Original's dot.
    static func overhang(mark: CGFloat) -> CGFloat {
        let rim = rim(mark: mark)
        return max(rim + 2 * rim, EditorOriginalDot.reach(mark: mark))
    }
    /// The depth of the row that holds the Adjust dial, the filter strip or the trim bar.
    static func row(control: CGFloat, mark: CGFloat) -> CGFloat { control + 2 * overhang(mark: mark) }
    /// The ruler's depth across its ticks.
    static func ruler(tick: CGFloat) -> CGFloat { 2 * tick }
}

/// Photos' small yellow "RESET", shown once the crop, straighten, rotation or aspect has
/// changed, just inside the top of the crop box.
struct EditorResetPill: View {
    let action: () -> Void

    var body: some View {
        Button("Reset", action: action)
            .textCase(.uppercase)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.small)
            .tint(.yellow)
            .foregroundStyle(.black)
    }
}

/// The editors' top bar, shared by the photo and video editors.
///
/// iPhone and iPad: Cancel, then the tab's tools (Undo / Redo, mute in the Video tab, rotate and
/// flip in Crop); the mode switch in the middle (in the bottom bar on narrow screens); then the
/// tab's trailing tool, •••, the controls' toggle in wide windows, and Done.
///
/// The Mac, as Photos for Mac: Revert to Original (once there is an edit) and the mode switch at
/// the leading end; at the trailing end one capsule holding Info and the tab's tools (Rotate and
/// Auto Enhance, mute in the Video tab), •••, and Done on its own. There is no Cancel: Esc
/// discards the edits (`EditorCancelShortcut`), and the controls always show.
struct EditorToolbar<Mode: Hashable & Identifiable, Tools: View, Trailing: View, More: View>: ToolbarContent {
    let isRegular: Bool
    let modes: [Mode]
    @Binding var mode: Mode
    let title: (Mode) -> String
    let hasChanges: Bool
    let canFinish: Bool
    let isSaving: Bool
    /// Whether the controls column shows beside the picture (iPad's wide windows).
    @Binding var showsControls: Bool
    /// Whether the Mac's Info card shows over the picture.
    @Binding var showsInfo: Bool
    /// The Mac's Revert to Original, in its own capsule just before the mode switch; nil (no
    /// button) until there is an edit to revert.
    var revertToOriginal: (() -> Void)? = nil
    let close: () -> Void
    let done: () -> Void
    @ViewBuilder let tools: Tools
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let more: More

    var body: some ToolbarContent {
        #if os(macOS)
        if let revertToOriginal {
            ToolbarItem(placement: .navigation) {
                EditorRevertButton(action: revertToOriginal)
            }
            .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItem(placement: .navigation) {
            Picker("Mode", selection: $mode.animation(.snappy)) {
                ForEach(modes) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Info", systemImage: showsInfo ? "info.circle.fill" : "info.circle") {
                withAnimation { showsInfo.toggle() }
            }
            .keyboardShortcut("i", modifiers: .command)
            .help("Info (⌘I)")
            .accessibilityValue(showsInfo ? "Shown" : "Hidden")
            tools
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            moreMenu
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) {
            EditorDoneButton(hasChanges: hasChanges, action: done)
                .disabled(!canFinish)
        }
        .sharedBackgroundVisibility(.hidden)
        #else
        ToolbarItem(placement: .topBarLeading) {
            EditorCancelButton(hasChanges: hasChanges, close: close)
        }
        // Cancel in a capsule of its own, the tools in the next.
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            tools
        }
        ToolbarItem(placement: isRegular ? .principal : .bottomBar) {
            EditorModeSwitch(modes: modes, mode: $mode, title: title, revertToOriginal: nil)
        }
        // The segmented control draws its own capsule.
        .sharedBackgroundVisibility(.hidden)
        ToolbarItemGroup(placement: .primaryAction) {
            trailing
            moreMenu
            if isRegular {
                Button(showsControls ? "Hide Controls" : "Show Controls", systemImage: "sidebar.trailing") {
                    withAnimation(.snappy) { showsControls.toggle() }
                }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            EditorDoneButton(hasChanges: hasChanges, action: done)
                .disabled(!canFinish)
        }
        #endif
    }

    private var moreMenu: some View {
        Menu {
            more
        } label: {
            Label("More", systemImage: isSaving ? "hourglass" : Self.moreSymbol)
        }
    }

    /// ••• as each platform's Photos draws it.
    private static var moreSymbol: String {
        #if os(macOS)
        "ellipsis.circle"
        #else
        "ellipsis"
        #endif
    }
}

/// The mode switch (Adjust / Filters / Crop, and Video for videos) and, on the Mac, Revert to
/// Original just before it. Both are glass capsules in one container, so when Revert comes or
/// goes the system morphs the capsules and the switch slides along in the same animation (the
/// system's default; Revert can come and go outside any animation of ours, as a slider moves).
struct EditorModeSwitch<Mode: Hashable & Identifiable>: View {
    let modes: [Mode]
    @Binding var mode: Mode
    let title: (Mode) -> String
    let revertToOriginal: (() -> Void)?

    @Namespace private var glass

    var body: some View {
        GlassEffectContainer {
            HStack {
                if let revertToOriginal {
                    EditorRevertButton(action: revertToOriginal)
                        .glassEffectID(GlassID.revert, in: glass)
                        .glassEffectTransition(.matchedGeometry)
                }
                Picker("Mode", selection: $mode.animation(.snappy)) {
                    ForEach(modes) { Text(title($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .editorStandardSegments()
                .glassEffectID(GlassID.modes, in: glass)
            }
        }
        .animation(.default, value: revertToOriginal != nil)
    }

    private nonisolated enum GlassID: Hashable { case revert, modes }
}

extension View {
    /// A segmented control's segments at their standard size rather than hugging their titles:
    /// the large control size, as the system's bars draw their own controls, and never squeezed
    /// below what they need.
    func editorStandardSegments() -> some View {
        controlSize(.large)
            .fixedSize()
    }
}

/// The Mac's Esc: closes the editor, first asking when there are changes to lose. (Photos for
/// Mac has no Cancel button.)
struct EditorCancelShortcut: View {
    let hasChanges: Bool
    let close: () -> Void

    @State private var confirmingDiscard = false

    var body: some View {
        Button("Cancel") {
            if hasChanges { confirmingDiscard = true } else { close() }
        }
        .keyboardShortcut(.cancelAction)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive, action: close)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Are you sure you want to discard your changes?")
        }
    }
}

/// Undo and Redo in the top bar. Their keys, ⌘Z and ⇧⌘Z, come from `EditorUndoShortcuts`,
/// which works in every tab.
struct EditorUndoButtons: View {
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        Button("Undo", systemImage: "arrow.uturn.backward", action: undo)
            .disabled(!canUndo)
        Button("Redo", systemImage: "arrow.uturn.forward", action: redo)
            .disabled(!canRedo)
    }
}

/// ⌘Z / ⇧⌘Z, in every tab (whether or not the Undo buttons show).
struct EditorUndoShortcuts: View {
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        ZStack {
            Button("Undo", action: undo).keyboardShortcut("z", modifiers: .command).disabled(!canUndo)
            Button("Redo", action: redo).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!canRedo)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// The Mac's tools in the toolbar, in every tab, as in Photos for Mac: Rotate and Auto
/// Enhance, after Info. Flip is in Crop's sidebar; Undo and Redo are ⌘Z and ⇧⌘Z.
struct EditorMacTools: View {
    @Bindable var model: EditorModel

    var body: some View {
        Button("Rotate", systemImage: "rotate.left") { withAnimation(.snappy) { model.rotateLeft() } }
            .keyboardShortcut("r", modifiers: .command)
            .help("Rotate (⌘R)")
            .disabled(model.state != .ready)
        Toggle("Auto Enhance", systemImage: "wand.and.stars",
               isOn: Binding(get: { model.recipe.isAutoActive }, set: { _ in model.toggle(.auto) }))
            .toggleStyle(.button)
            .help("Auto Enhance")
            .disabled(model.state != .ready || model.isComputingAuto)
    }
}

/// The Mac's Revert to Original, shown once there is an edit: removes every edit in the
/// editor (Undo brings them back); Done then forgets the saved edit, as in Photos for Mac.
struct EditorRevertButton: View {
    let action: () -> Void

    var body: some View {
        Button("Revert to Original", action: action)
            .buttonStyle(.glass)
            .controlSize(.large)
    }
}

extension View {
    /// Holding M shows the original, as in Photos (a hardware keyboard on iPad, the Mac).
    func editorHoldToShowOriginal(_ showsOriginal: Binding<Bool>) -> some View {
        modifier(EditorOriginalKey(showsOriginal: showsOriginal))
    }
}

/// Takes keyboard focus when the editor opens so M reaches it, whatever control is in use
/// (keys a focused slider or field doesn't use come up to here).
private struct EditorOriginalKey: ViewModifier {
    @Binding var showsOriginal: Bool
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($isFocused)
            .onAppear { isFocused = true }
            .onKeyPress(keys: ["m"], phases: [.down, .repeat, .up]) { press in
                showsOriginal = press.phase != .up
                return .handled
            }
    }
}

/// Crop's tools in the top bar: rotate, flip and the aspect ratio menu.
struct EditorCropTools: View {
    @Bindable var model: EditorModel

    var body: some View {
        Button("Rotate", systemImage: "rotate.left") { withAnimation(.snappy) { model.rotateLeft() } }
            .disabled(model.state != .ready)
        Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flip() }
            .disabled(model.state != .ready)
    }
}

/// The aspect ratios and the orientation, as a menu in the top bar.
struct EditorAspectMenu: View {
    @Bindable var model: EditorModel

    var body: some View {
        Menu {
            EditorAspectPickers(model: model)
        } label: {
            Label("Aspect Ratio", systemImage: model.recipe.cropAspect == .freeform ? "aspectratio" : "aspectratio.fill")
        }
        .disabled(model.state != .ready)
    }
}

/// The aspect ratio and orientation pickers (in the top bar's menu, or the Mac's sidebar).
struct EditorAspectPickers: View {
    @Bindable var model: EditorModel

    var body: some View {
        Picker("Aspect Ratio", selection: Binding(get: { model.recipe.cropAspect },
                                                  set: { aspect in withAnimation(.snappy) { model.setAspect(aspect) } })) {
            ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
        }
        Picker("Orientation", selection: Binding(get: { model.recipe.cropPortrait }, set: { portrait in
            withAnimation(.snappy) { model.setAspect(model.recipe.cropAspect, portrait: portrait) }
        })) {
            Label("Portrait", systemImage: "rectangle.portrait").tag(true)
            Label("Landscape", systemImage: "rectangle").tag(false)
        }
        .disabled(!model.recipe.cropAspect.hasOrientation)
    }
}

/// iPhone and iPad's Cancel: closes the editor, first asking in a pop-up that grows out of the
/// button (as Photos does) when there are changes to lose. (The Mac has `EditorCancelShortcut`.)
struct EditorCancelButton: View {
    let hasChanges: Bool
    let close: () -> Void

    @State private var confirmingDiscard = false

    var body: some View {
        Button("Cancel", systemImage: "xmark", role: .cancel) {
            if hasChanges { confirmingDiscard = true } else { close() }
        }
        .keyboardShortcut(.cancelAction)
        .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .hidden) {
            Button("Discard Changes", role: .destructive, action: close)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Are you sure you want to discard your changes?")
        }
    }
}

/// Done. On iPhone and iPad the bar's confirmation placement draws it as Photos' circle,
/// yellow while there are changes. On the Mac, as Photos for Mac's: the word in a plain capsule
/// at the large size, not a prominent or tinted one.
struct EditorDoneButton: View {
    let hasChanges: Bool
    let action: () -> Void

    var body: some View {
        Button("Done", systemImage: "checkmark", role: .confirm, action: action)
            .keyboardShortcut(.defaultAction)
            #if os(macOS)
            .buttonStyle(.glass)
            .controlSize(.large)
            .labelStyle(.titleOnly)
            #else
            .tint(hasChanges ? .yellow : nil)
            #endif
    }
}

// MARK: - Shared pieces of the filter strip and the tool dials

/// The picked filter's or tool's name in a small rounded box, uppercase and grey, as Photos
/// shows it over its filter strip and beside its tool dials.
struct EditorNamePill: View {
    /// What the pill's box is filled with.
    enum Fill {
        /// A flat grey (over the plain page).
        case solid
        /// A frosted box that takes on the colours behind it, for a pill that may lie over the
        /// picture.
        case frosted
    }

    let title: String
    var fill: Fill = .solid
    @ScaledMetric(relativeTo: .callout) private var mark = Metrics.Editor.Scaled.mark

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: mark, style: .continuous)
        let text = Text(title)
            .textCase(.uppercase)
            .font(.callout)
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 2 * mark)
            .padding(.vertical, mark / 2)
        switch fill {
        case .solid: text.background(.quinary, in: shape)
        case .frosted: text.background(.ultraThinMaterial, in: shape)
        }
    }
}

/// The small dot Photos puts beside the "Original" filter tile, so the unfiltered picture is
/// easy to find in the strip.
struct EditorOriginalDot: View {
    let mark: CGFloat

    /// How far the dot reaches out from the tile's edge: a gap of its own size, then the dot.
    static func reach(mark: CGFloat) -> CGFloat { 2 * mark }

    var body: some View {
        Circle()
            .fill(.primary)
            .frame(width: mark, height: mark)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Puts `EditorOriginalDot` outside this view's `edge`, centred along it (above a tile in a
    /// row, beside it in a column). It draws outside the view's frame and doesn't change layout.
    func editorOriginalDot(_ isShown: Bool, edge: Edge, mark: CGFloat) -> some View {
        let alignment: Alignment = switch edge {
        case .top: .top
        case .bottom: .bottom
        case .leading: .leading
        case .trailing: .trailing
        }
        let reach = EditorOriginalDot.reach(mark: mark)
        let offset: CGSize = switch edge {
        case .top: CGSize(width: 0, height: -reach)
        case .bottom: CGSize(width: 0, height: reach)
        case .leading: CGSize(width: -reach, height: 0)
        case .trailing: CGSize(width: reach, height: 0)
        }
        return overlay(alignment: alignment) {
            if isShown { EditorOriginalDot(mark: mark).offset(offset) }
        }
    }

    /// Photos' filter strip narrows its tiles away from the middle: the two beside the middle
    /// keep their size, the next ones are squeezed along the strip and drawn closer in, with a
    /// sliver between them. Pair it with `editorStripFade` on the strip. `axis` is the strip's
    /// scroll axis and `pitch` the tiles' laid-out spacing; the tiles are laid out edge to edge.
    func editorStripTaper(axis: Axis, pitch: CGFloat) -> some View {
        visualEffect { effect, proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else {
                return effect.scaleEffect(CGSize(width: 1, height: 1)).offset(.zero).opacity(1)
            }
            let horizontal = axis == .horizontal
            // How far this tile's centre is from the middle of the strip, in tiles.
            let centre = horizontal ? proxy.size.width / 2 - viewport.midX : proxy.size.height / 2 - viewport.midY
            let place = EditorStripTaper.place(distance: centre / pitch)
            let shift = (place.distance * pitch) - centre
            // Squeeze about the tile's own centre first, then move it, so the move isn't squeezed too.
            return effect
                .scaleEffect(horizontal ? CGSize(width: place.scale, height: 1) : CGSize(width: 1, height: place.scale))
                .offset(horizontal ? CGSize(width: shift, height: 0) : CGSize(width: 0, height: shift))
                .opacity(place.opacity)
        }
    }

    /// Fades a filter strip out towards both ends: fully drawn over the tiles the taper keeps
    /// whole, gone past the last tile it shows. `axis` is the strip's scroll axis.
    func editorStripFade(axis: Axis, pitch: CGFloat) -> some View {
        let reach = EditorStripTaper.reach * pitch
        let opaque = reach - pitch / 2
        return mask {
            GeometryReader { geometry in
                let length = max(1, axis == .horizontal ? geometry.size.width : geometry.size.height)
                let near = min(0.5, opaque / length), far = min(0.5, reach / length)
                LinearGradient(stops: [.init(color: .clear, location: 0.5 - far),
                                       .init(color: .black, location: 0.5 - near),
                                       .init(color: .black, location: 0.5 + near),
                                       .init(color: .clear, location: 0.5 + far)],
                               startPoint: axis == .horizontal ? .leading : .top,
                               endPoint: axis == .horizontal ? .trailing : .bottom)
            }
        }
    }
}

/// Where Photos draws a filter tile that is `distance` tiles from the middle of the strip.
nonisolated enum EditorStripTaper {
    private static let distances = Metrics.Editor.Math.taperDistances
    private static let scales = Metrics.Editor.Math.taperScales
    private static let opacities = Metrics.Editor.Math.taperOpacities

    struct Place: Equatable {
        var distance: Double
        var scale: Double
        var opacity: Double
    }

    /// How far the last tile that shows reaches from the middle, in tiles (its outer edge).
    static var reach: Double {
        let last = opacities.lastIndex(where: { $0 > 0 }) ?? 0
        return distances[last] + scales[last] / 2
    }

    static func place(distance: Double) -> Place {
        let a = abs(distance)
        let sign: Double = distance < 0 ? -1 : 1
        let last = distances.count - 1
        guard a < Double(last) else {
            // Past the last knot the tiles are hidden; keep them moving at the last spacing.
            let step = distances[last] - distances[last - 1]
            return Place(distance: sign * (distances[last] + (a - Double(last)) * step), scale: scales[last], opacity: 0)
        }
        let i = Int(a)
        let f = a - Double(i)
        func mix(_ values: [Double]) -> Double { values[i] + (values[i + 1] - values[i]) * f }
        return Place(distance: sign * mix(distances), scale: mix(scales), opacity: mix(opacities))
    }
}

extension ToolbarContent {
    /// On the Mac, for an item whose button draws its own glass (an explicit button style): the
    /// bar's glass behind it would add a second outline. On iPhone and iPad the bar styles these
    /// buttons itself.
    func editorOwnGlassOnMac() -> some ToolbarContent {
        #if os(macOS)
        sharedBackgroundVisibility(.hidden)
        #else
        self
        #endif
    }
}
