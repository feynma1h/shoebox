import SwiftUI

/// Colours of the editors, which follow the system appearance as Photos' editor does:
/// a white page with dark controls in light mode, black with light controls in dark.
enum EditorStyle {
    /// Around the photo or video.
    static var background: Color {
        #if os(macOS)
        Color(nsColor: .underPageBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    /// The page in Crop, as Photos has it: light grey in light mode, dark grey in dark, so
    /// the crop box and its marks (drawn in `ink`) stand out from the picture.
    /// Nonisolated: SwiftUI resolves the dynamic colour off the main thread.
    nonisolated static var cropBackground: Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { @Sendable appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 0x21 / 255, alpha: 1) : NSColor(white: 0xF3 / 255, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0x21 / 255, alpha: 1) : UIColor(white: 0xF3 / 255, alpha: 1)
        })
        #endif
    }

    /// The page behind the editor: `cropBackground` in Crop, `background` otherwise (and
    /// while a crop handle is dragged). Only the colour changes, so it fades in step with
    /// the zoom into or out of Crop.
    static func page(cropping: Bool) -> some View {
        Rectangle().fill(cropping ? cropBackground : background)
    }

    /// Outside the crop box: hidden under the Crop page at rest, and seen through the
    /// page colour at half strength while a handle is dragged (as Photos does).
    static func cropDimming(dragging: Bool) -> Color {
        dragging ? background.opacity(0.5) : cropBackground
    }

    /// Text, icons and tick marks drawn on `background`.
    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : .black
    }

    /// The video editor's trim bar (Photos' grey rounded bar behind the frames).
    static func trimBar(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.42) : Color(white: 0.72)
    }
}

extension EnvironmentValues {
    /// The editor shows Reset in its top bar (the iPad side layout, as Photos does there), so
    /// the crop box doesn't show its own.
    @Entry var editorResetInTopBar = false
}

/// Photos' small yellow "RESET" pill, shown once the crop, straighten, rotation or
/// aspect has changed: dark text on systemYellow in both appearances. The iPhone editor
/// puts it just inside the top of the crop box.
struct EditorResetPill: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("RESET")
                .font(.subheadline)
                .foregroundStyle(.black.opacity(0.68))
                .padding(.horizontal, 5)
                .frame(height: 26.5)
                .background(Color.yellow, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle().inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Reset")
    }
}

#if os(iOS)
/// The editors' top bar on iPhone and iPad, as Photos has it: ✕, then the tools of the
/// tab (Undo / Redo, or mute in the Video tab) in one capsule; on the right •••, then ✓.
/// They are real toolbar items, so they get the system's glass buttons (all the same
/// size) and the discard pop-up grows out of the ✕ as it does in Photos.
///
/// In the iPad side layout the trailing capsule also holds `trailing` before ••• (expand,
/// or the aspect ratio in Crop), and the title slot can hold Crop's RESET instead.
struct EditorToolbar<Tools: View, Trailing: View, More: View>: ToolbarContent {
    /// The tab's name, shown in the middle of the bar on iPad (as Photos does there).
    let title: String
    let hasChanges: Bool
    let canFinish: Bool
    let isSaving: Bool
    let close: () -> Void
    let done: () -> Void
    let tools: Tools
    let more: More
    /// Whether `trailing` shows.
    let showsTrailing: Bool
    let trailing: Trailing
    /// The middle of the bar holds the tab's name (iPad top bar).
    let titleSlot: Bool
    /// Hides the title (Photos shows none in Crop, or while the picture is expanded).
    let showsTitle: Bool
    /// Shows a yellow RESET in the title slot (Crop on iPad, once the crop changed).
    let reset: (() -> Void)?

    init(title: String, hasChanges: Bool, canFinish: Bool, isSaving: Bool, close: @escaping () -> Void,
         done: @escaping () -> Void, titleSlot: Bool, showsTrailing: Bool, showsTitle: Bool = true,
         reset: (() -> Void)? = nil,
         @ViewBuilder tools: () -> Tools, @ViewBuilder trailing: () -> Trailing, @ViewBuilder more: () -> More) {
        self.title = title
        self.hasChanges = hasChanges
        self.canFinish = canFinish
        self.isSaving = isSaving
        self.close = close
        self.done = done
        self.titleSlot = titleSlot
        self.showsTrailing = showsTrailing
        self.showsTitle = showsTitle
        self.reset = reset
        self.tools = tools()
        self.trailing = trailing()
        self.more = more()
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            EditorCancelButton(hasChanges: hasChanges, close: close)
        }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            tools
        }
        if titleSlot {
            ToolbarItem(placement: .principal) {
                if let reset {
                    EditorResetPill(action: reset)
                } else {
                    Text(title.uppercased())
                        .font(.subheadline.weight(.medium))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                        .opacity(showsTitle ? 1 : 0)
                }
            }
        }
        if showsTrailing {
            ToolbarItem(placement: .topBarTrailing) {
                trailing
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                more
            } label: {
                Label("More", systemImage: isSaving ? "hourglass" : "ellipsis")
            }
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            EditorDoneButton(hasChanges: hasChanges, action: done)
                .disabled(!canFinish)
        }
    }
}

/// ✕: closes the editor, first asking in a pop-up that grows out of the button (as
/// Photos does) when there are changes to lose.
struct EditorCancelButton: View {
    let hasChanges: Bool
    let close: () -> Void

    @State private var confirmingDiscard = false

    var body: some View {
        Button("Cancel", systemImage: "xmark") {
            if hasChanges { confirmingDiscard = true } else { close() }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .hidden) {
            Button("Discard Changes", role: .destructive, action: close)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Are you sure you want to discard your changes?")
        }
    }
}

/// ✓: yellow with a dark tick while there are changes, a plain glass circle with a grey
/// tick otherwise (as in Photos).
struct EditorDoneButton: View {
    let hasChanges: Bool
    let action: () -> Void

    var body: some View {
        if hasChanges {
            Button("Done", systemImage: "checkmark", action: action)
                .buttonStyle(.glassProminent)
                .tint(.yellow)
                .foregroundStyle(.black)
        } else {
            // A toolbar draws its buttons' labels in the tint; the tick is grey as in Photos.
            Button(action: action) {
                Label("Done", systemImage: "checkmark")
            }
            .tint(.secondary)
        }
    }
}

/// The mode tabs in a glass capsule: the selected one's label in the primary colour
/// with a small yellow triangle above it, the others grey (as in Photos).
struct EditorModeTabs<Mode: Hashable & Identifiable>: View {
    let modes: [Mode]
    @Binding var selection: Mode
    let title: (Mode) -> String
    let symbol: (Mode) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(modes) { mode in
                let selected = selection == mode
                Button {
                    withAnimation(.snappy) { selection = mode }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.yellow)
                            .opacity(selected ? 1 : 0)
                        Image(systemName: symbol(mode))
                            .font(.system(size: 19, weight: .medium))
                            .frame(height: 24)
                        Text(title(mode))
                            .font(.caption.weight(selected ? .semibold : .regular))
                    }
                    .frame(width: 72, height: 58)
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: Capsule())
    }
}

/// The mode tabs in the iPad side layout: a vertical glass capsule at the leading edge,
/// the selected tab in the primary colour with a small yellow triangle before its icon
/// (Photos' rail).
struct EditorModeRail<Mode: Hashable & Identifiable>: View {
    let modes: [Mode]
    @Binding var selection: Mode
    let title: (Mode) -> String
    let symbol: (Mode) -> String

    static var width: CGFloat { 76 }
    static var rowHeight: CGFloat { 64 }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(modes) { mode in
                let selected = selection == mode
                Button {
                    withAnimation(.snappy) { selection = mode }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: symbol(mode))
                            .font(.system(size: 20, weight: .medium))
                            .frame(height: 26)
                        Text(title(mode))
                            .font(.caption.weight(selected ? .semibold : .regular))
                    }
                    .frame(width: Self.width, height: Self.rowHeight)
                    .overlay(alignment: .leading) {
                        Image(systemName: "arrowtriangle.right.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.yellow)
                            .opacity(selected ? 1 : 0)
                            .padding(.leading, 17)
                            .padding(.bottom, 16)
                    }
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 18)
        .glassEffect(.regular, in: Capsule())
    }
}
#endif

// MARK: - Shared pieces of the filter strip and the tool dials

extension EditorStyle {
    /// Fill of `EditorNamePill` (Photos: #EFEFEF in light mode, #222222 in dark).
    static func pillFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.133) : Color(white: 0.937)
    }

    /// Text of `EditorNamePill` (Photos: #909090 in light mode, #989898 in dark).
    static func pillText(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.596) : Color(white: 0.565)
    }
}

/// The picked filter's or tool's name in a small tinted rounded box, uppercase and grey,
/// as Photos shows it over its filter strip and beside its tool dials.
struct EditorNamePill: View {
    /// What the pill's box is filled with.
    enum Fill {
        /// A flat grey (Photos' filter name over the plain panel).
        case solid
        /// A frosted box that takes on the colours behind it, for a pill that may lie over the
        /// picture's edge (Photos' Adjust tool name): #EDEDED / #8F8F8F over the light panel,
        /// picture-tinted greys over the picture, darker in dark mode.
        case frosted
    }

    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var fill: Fill = .solid

    static let cornerRadius: CGFloat = 4

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let text = Text(title.uppercased())
            .font(.callout)
            .tracking(-0.2)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.top, 3.2)
            .padding(.bottom, 2.5)
        switch fill {
        case .solid:
            text
                .foregroundStyle(EditorStyle.pillText(colorScheme))
                .background(EditorStyle.pillFill(colorScheme), in: shape)
        case .frosted:
            text
                .foregroundStyle(.secondary)
                .background(Color(white: colorScheme == .dark ? 0.16 : 0.9).opacity(0.55), in: shape)
                .background(.ultraThinMaterial, in: shape)
        }
    }
}

/// The small dot Photos puts beside the "Original" filter tile, so the unfiltered picture is
/// easy to find in the strip: black in light mode, white in dark.
struct EditorOriginalDot: View {
    @Environment(\.colorScheme) private var colorScheme

    static let size: CGFloat = 5
    /// From the dot to the edge of the tile it marks.
    static let gap: CGFloat = 6.5
    /// How far the dot reaches out from the tile's edge.
    static var reach: CGFloat { size + gap }

    var body: some View {
        Circle()
            .fill(EditorStyle.ink(colorScheme))
            .frame(width: Self.size, height: Self.size)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Puts `EditorOriginalDot` outside this view's `edge`, centred along it (above a tile in a
    /// row, beside it in a column). It draws outside the view's frame and doesn't change layout.
    func editorOriginalDot(_ isShown: Bool, edge: Edge) -> some View {
        let alignment: Alignment = switch edge {
        case .top: .top
        case .bottom: .bottom
        case .leading: .leading
        case .trailing: .trailing
        }
        let reach = EditorOriginalDot.reach
        let offset: CGSize = switch edge {
        case .top: CGSize(width: 0, height: -reach)
        case .bottom: CGSize(width: 0, height: reach)
        case .leading: CGSize(width: -reach, height: 0)
        case .trailing: CGSize(width: reach, height: 0)
        }
        return overlay(alignment: alignment) {
            if isShown { EditorOriginalDot().offset(offset) }
        }
    }

    /// Photos' filter strip narrows its tiles away from the middle: the two beside the middle
    /// keep their size, the next ones are squeezed along the strip and drawn closer in, with a
    /// sliver between them. Pair it with `editorStripFade` on the strip. `axis` is the strip's scroll axis and
    /// `pitch` the tiles' laid-out spacing; the tiles themselves are laid out edge to edge. `spread` stretches
    /// the narrowing over more tiles (Photos' iPad column narrows about half as fast as its iPhone strip).
    func editorStripTaper(axis: Axis, pitch: CGFloat, spread: CGFloat = 1) -> some View {
        visualEffect { effect, proxy in
            guard let viewport = proxy.bounds(of: .scrollView) else {
                return effect.scaleEffect(CGSize(width: 1, height: 1)).offset(.zero).opacity(1)
            }
            let horizontal = axis == .horizontal
            // How far this tile's centre is from the middle of the strip, in tiles.
            let centre = horizontal ? proxy.size.width / 2 - viewport.midX : proxy.size.height / 2 - viewport.midY
            let unit = pitch * spread
            let place = EditorStripTaper.place(distance: centre / unit)
            let shift = (place.distance * unit) - centre
            // Squeeze about the tile's own centre first, then move it, so the move isn't squeezed too.
            return effect
                .scaleEffect(horizontal ? CGSize(width: place.scale, height: 1) : CGSize(width: 1, height: place.scale))
                .offset(horizontal ? CGSize(width: shift, height: 0) : CGSize(width: 0, height: shift))
                .opacity(place.opacity)
        }
    }
}

extension View {
    /// Fades a filter strip out towards both ends as Photos does: fully drawn up to `opaque` points
    /// from its middle, gone at `clear`. `axis` is the strip's scroll axis.
    func editorStripFade(axis: Axis, opaque: CGFloat = 162, clear: CGFloat = 178) -> some View {
        mask {
            GeometryReader { geometry in
                let length = max(1, axis == .horizontal ? geometry.size.width : geometry.size.height)
                let near = min(0.5, opaque / length), far = min(0.5, clear / length)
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

/// Where Photos draws a filter tile that is `distance` tiles from the middle of the strip
/// (measured on iPhone: tiles 52, 52, 44, 36 pt wide out from the middle, 2 pt apart after the first).
nonisolated enum EditorStripTaper {
    /// Drawn distance from the middle, in tiles, at whole-tile distances 0, 1, 2, …
    private static let distances: [Double] = [0, 1, 1.962, 2.769, 3.413, 3.904]
    /// Size along the strip at those distances.
    private static let scales: [Double] = [1, 1, 0.846, 0.692, 0.538, 0.385]
    /// The strip's ends fade out with `editorStripFade`; the tiles past them are hidden.
    private static let opacities: [Double] = [1, 1, 1, 1, 1, 0]

    struct Place: Equatable {
        var distance: Double
        var scale: Double
        var opacity: Double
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
