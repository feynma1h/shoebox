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

/// Photos' small yellow "RESET" in a rounded rectangle, shown once the crop, straighten,
/// rotation or aspect has changed, at the top of the crop area.
struct EditorResetPill: View {
    let action: () -> Void

    var body: some View {
        Button("Reset", action: action)
            .textCase(.uppercase)
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle)
            .controlSize(.small)
            .tint(.yellow)
            .foregroundStyle(.black)
    }
}

/// The editors' top bar, shared by the photo and video editors.
///
/// iPhone and iPad: Cancel, then the tab's tools (Undo / Redo, mute in the Video tab, rotate and
/// flip in Crop); the tab's name in the middle (wide windows), with `EditorModePill` in the
/// bottom bar on narrow screens (wide windows have it beside the picture instead); then the
/// tab's trailing tool, ••• and Done. The controls always show beside the picture in wide
/// windows, as in Photos (no toggle).
///
/// The Mac, as Photos for Mac: the window's toolbar has two parts. Over the photo (`.photo`),
/// Revert to Original at the leading edge (once there is an edit) and the mode switch, centred.
/// Over the panel beside it, which runs the window's full height (`EditorPanelSlot`), one capsule
/// holding •••, Info and the tab's tools (Rotate and Auto Enhance, mute in the Video tab), and
/// Done on its own at the trailing edge (`.panel`). There is no Cancel: Esc
/// discards the edits (`EditorCancelShortcut`), and the controls always show (no toggle, as in
/// Photos for Mac). Save as Copy is in ••• and the File menu (`EditorCommands`). Every item fits
/// the window at its smallest, so none falls into the bar's overflow menu.
struct EditorToolbar<Mode: Hashable & Identifiable, Tools: View, Trailing: View, More: View>: ToolbarContent {
    let isRegular: Bool
    let modes: [Mode]
    @Binding var mode: Mode
    let title: (Mode) -> String
    /// Each mode's icon, for iPhone's `EditorModePill`.
    let symbol: (Mode) -> String
    let hasChanges: Bool
    let canFinish: Bool
    let isSaving: Bool
    /// Whether the Mac's Info card shows over the picture.
    @Binding var showsInfo: Bool
    /// The Mac's Revert to Original, in its own capsule left of the mode switch; nil (no
    /// button) until there is an edit to revert.
    var revertToOriginal: (() -> Void)? = nil
    /// Which part of the Mac's window toolbar this is (iPhone and iPad have one bar).
    var part: EditorToolbarPart = .photo
    /// Where the Mac's photo bar has its items, so the photo's side keeps room for them.
    var photoBar: Binding<EditorPhotoBar>? = nil
    let close: () -> Void
    let done: () -> Void
    @ViewBuilder let tools: Tools
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let more: More

    var body: some ToolbarContent {
        #if os(macOS)
        switch part {
        case .photo:
            // Revert at the photo's leading edge, left of the mode switch; an item of its own, so
            // the switch stays centred. Until there is an edit it is there but unseen, so its room
            // is measured (`EditorPhotoBar`) and the bar doesn't change as it comes and goes.
            ToolbarItem(placement: .navigation) {
                EditorRevertButton(action: revertToOriginal ?? {})
                    .opacity(revertToOriginal == nil ? 0 : 1)
                    .disabled(revertToOriginal == nil)
                    .accessibilityHidden(revertToOriginal == nil)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        // From its place in the bar (in the overflow menu it has none).
                        guard frame.minX > 0 else { return }
                        Task { @MainActor in photoBar?.update { $0.see(revert: frame) } }
                    }
            }
            // The button draws its own glass; the bar's behind it would add a second outline.
            .sharedBackgroundVisibility(.hidden)
            // The switch is the item itself, on the bar's glass (no hand-made capsule around it): the
            // bar then sizes its segments as it does its own, and the selected one's pill fills its
            // segment instead of hugging the title. The principal placement centres it over the
            // photo, in the photo's part of the bar.
            ToolbarItem(placement: .principal) {
                modeSwitch
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                        Task { @MainActor in photoBar?.update { $0.see(modes: width) } }
                    }
            }
        case .panel:
            ToolbarItemGroup {
                moreMenu
                Button("Info", systemImage: showsInfo ? "info.circle.fill" : "info.circle") {
                    withAnimation { showsInfo.toggle() }
                }
                .keyboardShortcut("i", modifiers: .command)
                .help("Info (⌘I)")
                .accessibilityValue(showsInfo ? "Shown" : "Hidden")
                tools
            }
            // Done on its own at the panel's trailing edge.
            ToolbarSpacer(.flexible)
            ToolbarItem {
                EditorDoneButton(hasChanges: hasChanges, action: done)
                    .disabled(!canFinish)
            }
            // Done draws its own glass, in a capsule of its own.
            .sharedBackgroundVisibility(.hidden)
        }
        #else
        ToolbarItem(placement: .topBarLeading) {
            EditorCancelButton(hasChanges: hasChanges, close: close)
        }
        // Cancel in a capsule of its own, the tools in the next.
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            tools
        }
        // On narrow screens the mode switch is `EditorModePill` in the bottom bar, as Photos for
        // iPhone's; in wide windows it stands beside the picture (see `EditorScaffold`).
        if !isRegular {
            ToolbarItem(placement: .bottomBar) {
                EditorModePill(axis: .horizontal, modes: modes, mode: $mode, symbol: symbol, title: title)
            }
            // The pill draws its own glass.
            .sharedBackgroundVisibility(.hidden)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            trailing
            moreMenu
        }
        ToolbarItem(placement: .confirmationAction) {
            EditorDoneButton(hasChanges: hasChanges, action: done)
                .disabled(!canFinish)
        }
        #endif
    }

    /// The Mac's mode switch, as Photos for Mac's (iPhone and iPad have `EditorModePill`).
    private var modeSwitch: some View {
        Picker("Mode", selection: $mode.animation(.snappy)) {
            ForEach(modes) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var moreMenu: some View {
        Menu {
            more
        } label: {
            Label("More", systemImage: isSaving ? "hourglass" : Self.moreSymbol)
        }
        #if os(macOS)
        // A button like its neighbours in the capsule, as Photos for Mac's •••; with the
        // indicator the bar draws the menu in a capsule of its own.
        .menuIndicator(.hidden)
        #endif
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

/// Where the Mac photo bar's items are, measured on screen: Revert at the leading edge (in the
/// window) and the centred mode switch's width. Each keeps the most it has been seen to need (in
/// the overflow menu the switch shrinks to a button), so the room it asks for only grows and the
/// window's minimum that follows from it can't feed back into it.
struct EditorPhotoBar: Equatable {
    private(set) var revert: CGRect = .zero
    private(set) var modes: CGFloat = 0

    mutating func see(revert frame: CGRect) {
        if frame.maxX > revert.maxX { revert = frame }
    }

    mutating func see(modes width: CGFloat) {
        modes = max(modes, width)
    }

    /// The narrowest the photo's side can be with both in the bar: the switch centred, clear of
    /// Revert by the system's spacing on each side. nil until both have been measured.
    var minWidth: CGFloat? {
        guard revert.width > 0, modes > 0 else { return nil }
        let spacing = ViewSpacing().distance(to: ViewSpacing(), along: .horizontal)
        return 2 * (revert.maxX + spacing) + modes
    }
}

private extension Binding where Value == EditorPhotoBar {
    /// Writes only a real change: a write redraws the toolbar, which measures its items again.
    func update(_ change: (inout EditorPhotoBar) -> Void) {
        var next = wrappedValue
        change(&next)
        if next != wrappedValue { wrappedValue = next }
    }
}

/// The two parts of the Mac editor's window toolbar: the one over the photo, and the one over the
/// panel beside it (see `EditorToolbar`).
enum EditorToolbarPart {
    case photo
    case panel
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
/// editor (Undo brings them back); Done then forgets the saved edit, as in Photos for Mac. At the
/// extra-large size, the bar's own height for its items, as the mode switch beside it.
struct EditorRevertButton: View {
    let action: () -> Void

    var body: some View {
        Button("Revert to Original", action: action)
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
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
/// yellow while there are changes. On the Mac, as Photos for Mac's: the word in a plain capsule,
/// not a prominent or tinted one, at the extra-large size, as tall as the capsule beside it.
struct EditorDoneButton: View {
    let hasChanges: Bool
    let action: () -> Void

    var body: some View {
        Button("Done", systemImage: "checkmark", role: .confirm, action: action)
            .keyboardShortcut(.defaultAction)
            #if os(macOS)
            .buttonStyle(.glass)
            .controlSize(.extraLarge)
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
