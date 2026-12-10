import SwiftUI

/// A value as the editors show it: adjustments and filter strength as whole numbers from
/// −100 to 100, as Photos shows them.
func editorDisplayed(_ value: Double, scale: Double = Metrics.Editor.Math.displayScale) -> Int {
    Int((value * scale).rounded())
}

// MARK: - Panel

/// The controls of one tab, in one arrangement for every tab: the tool's name, a row (the
/// Adjust dial, the filter strip, the trim bar) and the ruler. Along the bottom of a narrow
/// screen they are stacked under one another (`axis` horizontal); in a wide window's column
/// the row and the ruler stand side by side (`axis` vertical). A tab without a row or ruler
/// keeps their room, so the panel is the same height (and the column the same width) in every
/// tab and the picture doesn't move.
struct EditorPanel<Name: View, Row: View, Ruler: View>: View {
    let axis: Axis
    @ViewBuilder var name: Name
    @ViewBuilder var row: Row
    @ViewBuilder var ruler: Ruler

    private var metrics = EditorMetrics()

    init(axis: Axis, @ViewBuilder name: () -> Name, @ViewBuilder row: () -> Row,
         @ViewBuilder ruler: () -> Ruler) {
        self.axis = axis
        self.name = name()
        self.row = row()
        self.ruler = ruler()
    }

    var body: some View {
        switch axis {
        case .horizontal:
            VStack {
                name
                row.frame(height: metrics.row)
                ruler.frame(height: metrics.ruler)
            }
        case .vertical:
            EditorColumnLayout {
                name
                // Every tab keeps the row's room here, so the column is one width in all of them.
                HStack {
                    row.frame(width: metrics.row)
                    ruler.frame(width: metrics.ruler)
                }
            }
        }
    }
}

/// The column's arrangement: the name over the row and ruler, as wide as the row and ruler
/// side by side and no wider. A long name is fitted to that width (the name pill shrinks its
/// text), so it never widens the column.
struct EditorColumnLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let controls = subviews.last else { return .zero }
        let width = controls.sizeThatFits(.unspecified).width
        return CGSize(width: width, height: proposal.height ?? controls.sizeThatFits(.unspecified).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let name = subviews[0], controls = subviews[1]
        let nameSize = name.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        name.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                   proposal: ProposedViewSize(width: bounds.width, height: nameSize.height))
        let gap = name.spacing.distance(to: controls.spacing, along: .vertical)
        let top = bounds.minY + nameSize.height + gap
        controls.place(at: CGPoint(x: bounds.midX, y: top), anchor: .top,
                       proposal: ProposedViewSize(width: bounds.width, height: max(0, bounds.maxY - top)))
    }
}

// MARK: - Ruler

/// Photos' value ruler: tick marks that slide under a fixed centre line. Horizontal under the
/// picture; vertical in a wide window's column, where (as in Photos) higher values lie above
/// the centre line, so the ticks follow the finger and a drag downwards raises the value.
/// The ticks are half a long tick apart, so a drag moves the value the same distance per tick
/// at every text size.
struct EditorRuler: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    /// Value between two ticks; every `ticksPerMajor`th tick is long.
    var tickStep: Double
    /// Where the ruler snaps and shows its dot.
    var neutral: Double = 0
    var axis = Axis.horizontal
    /// The centre line is yellow while its tool is in use, grey otherwise.
    var isActive = true
    /// How VoiceOver reads the value (`editorDisplayed`'s scale; 1 for degrees).
    var displayScale = Metrics.Editor.Math.displayScale
    /// True when a drag starts, false when it ends (one Undo step per drag).
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragStart: Double?
    @State private var snaps = 0
    @ScaledMetric(relativeTo: .body) private var tick = Metrics.Editor.Scaled.tick
    @ScaledMetric(relativeTo: .body) private var mark = Metrics.Editor.Scaled.mark

    private var pointsPerUnit: CGFloat { tick / 2 / tickStep }
    /// Horizontal: higher values to the right of the centre line; vertical: above it.
    private var direction: CGFloat { axis == .horizontal ? 1 : -1 }

    var body: some View {
        Canvas { context, size in draw(in: &context, size: size) }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if dragStart == nil {
                            dragStart = value
                            onEditingChanged(true)
                        }
                        guard let start = dragStart else { return }
                        let along = axis == .horizontal ? drag.translation.width : drag.translation.height
                        var next = start - Double(direction * along / pointsPerUnit)
                        next = min(max(next, range.lowerBound), range.upperBound)
                        if abs(next - neutral) < tickStep / 2 { next = neutral }
                        if next == neutral, value != neutral { snaps += 1 }
                        value = next
                    }
                    .onEnded { _ in
                        if dragStart != nil { onEditingChanged(false) }
                        dragStart = nil
                    }
            )
            .sensoryFeedback(.selection, trigger: snaps)
            .accessibilityElement()
            .accessibilityValue(Text("\(editorDisplayed(value, scale: displayScale))"))
            .accessibilityAdjustableAction { direction in
                let step = tickStep * Double(Metrics.Editor.Math.ticksPerMajor)
                switch direction {
                case .increment: value = min(value + step, range.upperBound)
                case .decrement: value = max(value - step, range.lowerBound)
                @unknown default: break
                }
            }
    }

    /// The ticks' indices within the range.
    private var tickIndices: ClosedRange<Int>? {
        let first = (range.lowerBound / tickStep).rounded(.up)
        let last = (range.upperBound / tickStep).rounded(.down)
        return first <= last ? Int(first)...Int(last) : nil
    }

    /// Draws along the ruler's axis; the ticks stand on its far edge (the bottom, or the trailing edge).
    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let horizontal = axis == .horizontal
        let length = horizontal ? size.width : size.height
        let depth = horizontal ? size.height : size.width
        let center = length / 2
        /// A rectangle `along` × `across` in the ruler's own terms.
        func rect(along: CGFloat, alongLength: CGFloat, across: CGFloat, acrossLength: CGFloat) -> CGRect {
            horizontal ? CGRect(x: along, y: across, width: alongLength, height: acrossLength)
                : CGRect(x: across, y: along, width: acrossLength, height: alongLength)
        }
        if let indices = tickIndices {
            for index in indices {
                let tickValue = Double(index) * tickStep
                let position = center + direction * CGFloat(tickValue - value) * pointsPerUnit
                guard position > -1, position < length + 1 else { continue }
                let major = index % Metrics.Editor.Math.ticksPerMajor == 0
                let height = major ? tick : tick / 2
                var tickContext = context
                let edge = Metrics.Editor.Math.rulerEndOpacity
                tickContext.opacity = 1 - min(abs(position - center) / center, 1) * (1 - edge)
                tickContext.fill(Path(rect(along: position - 0.5, alongLength: 1, across: depth - height, acrossLength: height)),
                                 with: .style(major ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary)))
                if abs(tickValue - neutral) < tickStep / 2 {
                    let dot = rect(along: position - mark / 2, alongLength: mark, across: depth - tick - 2 * mark, acrossLength: mark)
                    tickContext.fill(Path(ellipseIn: dot), with: .style(.primary))
                }
            }
        }
        let indicator = rect(along: center - 1, alongLength: 2, across: 0, acrossLength: depth)
        context.fill(Path(roundedRect: indicator, cornerRadius: 1),
                     with: isActive ? .color(.yellow) : .style(.tertiary))
    }
}

// MARK: - Scroller

/// A row (or column) of items that scrolls and snaps, the centred item being the selected one:
/// the Adjust dial's buttons and the filter strip's tiles.
struct EditorScroller<Item: Identifiable, Cell: View>: View where Item.ID == String {
    let axis: Axis
    let items: [Item]
    @Binding var scrolledID: String?
    /// The items' side along the scroll axis, for centring the first and last.
    let side: CGFloat
    /// Between the items; nil for the default spacing.
    var spacing: CGFloat?
    /// Room across the items (for what draws outside them).
    var overhang: CGFloat = 0
    var onScrollPhaseChange: (ScrollPhase, ScrollPhase) -> Void = { _, _ in }
    @ViewBuilder let cell: (Item) -> Cell

    var body: some View {
        GeometryReader { geometry in
            let length = axis == .horizontal ? geometry.size.width : geometry.size.height
            ScrollView(axis == .horizontal ? .horizontal : .vertical) {
                Group {
                    if axis == .horizontal {
                        LazyHStack(spacing: spacing) { cells }
                            .padding(.vertical, overhang)
                    } else {
                        LazyVStack(spacing: spacing) { cells }
                            .padding(.horizontal, overhang)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .contentMargins(axis == .horizontal ? .horizontal : .vertical, max(0, (length - side) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $scrolledID, anchor: .center)
            .onScrollPhaseChange(onScrollPhaseChange)
        }
    }

    private var cells: some View {
        ForEach(items) { item in
            cell(item).id(item.id)
        }
    }
}

// MARK: - Adjust

/// The Adjust tool: the selected tool's name, the dial of round tool buttons (scrolls; the
/// centred one is selected) and the ruler.
struct AdjustToolDial: View {
    @Bindable var model: EditorModel
    var axis = Axis.horizontal
    @State private var scrolledID: String?
    private var metrics = EditorMetrics()

    init(model: EditorModel, axis: Axis = .horizontal) {
        self.model = model
        self.axis = axis
    }

    private var tool: EditorTool { model.selectedTool }

    var body: some View {
        EditorPanel(axis: axis) {
            EditorNamePill(title: tool.title)
                .animation(nil, value: tool)
        } row: {
            EditorScroller(axis: axis, items: EditorTool.all, scrolledID: $scrolledID, side: metrics.control) { tool in
                ToolButton(tool: tool, value: model.value(of: tool), isSelected: tool == self.tool,
                           isOff: model.isOff(tool), isBusy: tool == .auto && model.isComputingAuto)
                    .onTapGesture { tap(tool) }
            }
            .onChange(of: scrolledID) { _, id in
                if let id, let tool = EditorTool.all.first(where: { $0.id == id }) { model.selectedTool = tool }
            }
            .onAppear { scrolledID = tool.id }
            .onChange(of: model.selectedTool) { _, tool in
                if scrolledID != tool.id { scrolledID = tool.id }
            }
        } ruler: {
            EditorRuler(value: Binding(get: { model.value(of: tool) }, set: { model.setValue($0, for: tool) }),
                        range: tool.range, tickStep: 1 / Metrics.Editor.Math.ticksPerUnit, axis: axis,
                        isActive: !rulerIsDimmed,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                .disabled(rulerIsDimmed)
        }
    }

    /// Auto not applied yet, or the tool switched off: the ruler is greyed out.
    private var rulerIsDimmed: Bool {
        (tool == .auto && model.recipe.auto == nil) || model.isOff(tool)
    }

    /// As in Photos: a tap on the selected button switches its tool off or back on;
    /// a tap on another one only selects it (Auto is also applied the first time).
    private func tap(_ tapped: EditorTool) {
        if tapped == tool {
            withAnimation(.snappy) { model.toggle(tapped) }
        } else {
            withAnimation(.snappy) { scrolledID = tapped.id }
            model.selectedTool = tapped
            if tapped == .auto, model.recipe.auto == nil { model.applyAuto() }
        }
    }
}

/// A round tool button: icon, or the value while selected; a yellow ring shows how far it is set.
struct ToolButton: View {
    let tool: EditorTool
    let value: Double
    let isSelected: Bool
    /// Switched off: the icon dimmed instead of the value, no ring.
    var isOff = false
    var isBusy = false
    private var metrics = EditorMetrics()

    init(tool: EditorTool, value: Double, isSelected: Bool, isOff: Bool = false, isBusy: Bool = false) {
        self.tool = tool
        self.value = value
        self.isSelected = isSelected
        self.isOff = isOff
        self.isBusy = isBusy
    }

    private var fraction: Double {
        let span = max(abs(tool.range.lowerBound), abs(tool.range.upperBound))
        return span > 0 ? min(abs(value) / span, 1) : 0
    }

    private var displayed: Int { editorDisplayed(value) }

    var body: some View {
        let ring = metrics.mark / 2
        ZStack {
            Circle()
                .fill(isSelected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.quinary))
            Circle()
                .strokeBorder(isSelected ? AnyShapeStyle(.secondary) : AnyShapeStyle(.quaternary), lineWidth: 1)
            if fraction > 0, !isOff {
                Circle()
                    .inset(by: ring / 2)
                    .trim(from: 0, to: fraction)
                    .stroke(.yellow, style: StrokeStyle(lineWidth: ring, lineCap: .round))
                    // Starting at the top, a quarter turn back from where a circle starts.
                    .rotationEffect(.radians(-.pi / 2))
                    .scaleEffect(x: value < 0 ? -1 : 1)
            }
            if isBusy {
                ProgressView().controlSize(.small)
            } else if isSelected, displayed != 0, tool != .auto, !isOff {
                Text("\(displayed)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .minimumScaleFactor(0.5)
            } else {
                Image(systemName: tool.symbol)
                    .imageScale(.large)
                    .foregroundStyle(isOff ? AnyShapeStyle(.tertiary)
                                     : tool == .auto && value > 0 ? AnyShapeStyle(.yellow) : AnyShapeStyle(.primary))
            }
        }
        .foregroundStyle(.primary)
        .frame(width: metrics.control, height: metrics.control)
        .contentShape(Circle())
        .accessibilityElement()
        .accessibilityLabel(tool.title)
        .accessibilityValue(isOff ? Text("Off") : Text("\(displayed)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isSelected && displayed != 0 ? Text(isOff ? "Tap to switch on" : "Tap to switch off") : Text(""))
    }
}

// MARK: - Filters

/// The filters as Photos shows them: a strip of touching tiles (scrolls; the centred one is
/// picked, raised on its white rim), narrowing and fading towards its ends, a dot beside
/// Original, the filter's name, and the strength ruler once a filter is picked.
struct FilterStrip: View {
    @Bindable var model: EditorModel
    var axis = Axis.horizontal
    @State private var scrolledID: String?
    private var metrics = EditorMetrics()

    init(model: EditorModel, axis: Axis = .horizontal) {
        self.model = model
        self.axis = axis
    }

    var body: some View {
        EditorPanel(axis: axis) {
            EditorNamePill(title: model.recipe.filter.title)
        } row: {
            strip
        } ruler: {
            EditorRuler(value: $model.recipe.filterIntensity, range: 0...1, tickStep: 1 / Metrics.Editor.Math.ticksPerUnit,
                        neutral: 1, axis: axis,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                .opacity(model.recipe.filter == .original ? 0 : 1)
                .disabled(model.recipe.filter == .original)
        }
    }

    private var strip: some View {
        let tile = metrics.control
        let all = EditFilter.allCases
        return EditorScroller(axis: axis, items: all, scrolledID: $scrolledID, side: tile, spacing: 0,
                              overhang: metrics.overhang,
                              // Scrolling through the filters picks each one in turn: one Undo step per scroll.
                              onScrollPhaseChange: { old, new in
                                  if old == .idle, new != .idle { model.beginChange() }
                                  if old != .idle, new == .idle { model.endChange() }
                              }) { filter in
            FilterTile(filter: filter, image: model.filterThumbnails[filter],
                       isSelected: model.recipe.filter == filter, side: tile,
                       stripEnd: filter == all.first ? (axis == .horizontal ? .leading : .top)
                           : filter == all.last ? (axis == .horizontal ? .trailing : .bottom) : nil)
                .editorOriginalDot(filter == .original, edge: axis == .horizontal ? .top : .leading, mark: metrics.mark)
                .editorStripTaper(axis: axis, pitch: tile)
                // The picked tile's rim lies over its neighbours' edges.
                .zIndex(model.recipe.filter == filter ? 1 : 0)
                .onTapGesture {
                    withAnimation(.snappy) { scrolledID = filter.id }
                    model.selectFilter(filter)
                }
        }
        .editorStripFade(axis: axis, pitch: tile)
        .onChange(of: scrolledID) { _, id in
            if let id, let filter = EditFilter(rawValue: id), filter != model.recipe.filter { model.selectFilter(filter) }
        }
        .onAppear { scrolledID = model.recipe.filter.id }
        .onChange(of: model.recipe.filter) { _, filter in
            if scrolledID != filter.id { scrolledID = filter.id }
        }
    }
}

/// One filter's preview, `side` × `side` (or filling a square when `side` is nil, as in the
/// Mac's grid); the picked tile's rim and shadow are drawn outside that square.
struct FilterTile: View {
    /// How the picked tile stands out.
    enum Selection {
        /// Raised on a white rim with a soft shadow, over its neighbours (Photos' filter strip).
        case raised
        /// A yellow outline (the Mac's filter grid).
        case outlined
    }

    let filter: EditFilter
    let image: CGImage?
    let isSelected: Bool
    var side: CGFloat?
    /// Rounds the tile's corners (the Mac's grid); strip tiles are square so neighbours meet edge to edge.
    var isRounded = false
    /// The end of a strip this tile closes, if any: its two outer corners are rounded, as the
    /// ends of Photos' strip are.
    var stripEnd: Edge? = nil
    var selection: Selection = .raised
    private var metrics = EditorMetrics()

    init(filter: EditFilter, image: CGImage?, isSelected: Bool, side: CGFloat? = nil, isRounded: Bool = false,
         stripEnd: Edge? = nil, selection: Selection = .raised) {
        self.filter = filter
        self.image = image
        self.isSelected = isSelected
        self.side = side
        self.isRounded = isRounded
        self.stripEnd = stripEnd
        self.selection = selection
    }

    private var isRaised: Bool { isSelected && selection == .raised }
    private var radius: CGFloat { isRounded ? 2 * metrics.mark : isRaised ? metrics.rim : 0 }

    private var shape: UnevenRoundedRectangle {
        var radii = RectangleCornerRadii(topLeading: radius, bottomLeading: radius,
                                         bottomTrailing: radius, topTrailing: radius)
        if !isRaised, let stripEnd {
            let end = max(radius, metrics.rim)
            switch stripEnd {
            case .leading: radii.topLeading = end; radii.bottomLeading = end
            case .trailing: radii.topTrailing = end; radii.bottomTrailing = end
            case .top: radii.topLeading = end; radii.topTrailing = end
            case .bottom: radii.bottomLeading = end; radii.bottomTrailing = end
            }
        }
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous)
    }

    var body: some View {
        Color.clear
            .frame(width: side, height: side)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(.quinary)
                }
            }
            .clipShape(shape)
            .background {
                if isRaised {
                    RoundedRectangle(cornerRadius: radius + metrics.rim, style: .continuous)
                        .fill(.white)
                        .padding(-metrics.rim)
                        .shadow(radius: metrics.rim)
                }
            }
            .overlay {
                if isSelected && selection == .outlined {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(.yellow, lineWidth: metrics.mark / 2)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(filter.title)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Crop

/// Crop's straighten ruler under its name and angle. (Rotate, flip and the aspect ratios are
/// in the top bar.)
struct CropStraightenControls: View {
    @Bindable var model: EditorModel
    var axis = Axis.horizontal

    var body: some View {
        EditorPanel(axis: axis) {
            EditorNamePill(title: String(localized: "Straighten \(editorDisplayed(model.recipe.straighten, scale: 1))°"))
                .monospacedDigit()
        } row: {
            Color.clear
        } ruler: {
            EditorRuler(value: $model.recipe.straighten, range: EditRecipe.straightenRange, tickStep: 1, axis: axis,
                        displayScale: 1,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
        }
    }
}

// MARK: - Mac sidebar

#if os(macOS)
/// Photos for Mac style: the tools of the current mode in a plain list beside the picture.
/// Adjust is a list of collapsible groups (Light, Color, Black & White, White Balance, …), one
/// row each, separated by the list's own separators: the group's line (name, then Revert once
/// something in it changed, Auto where it makes sense, and a checkmark that switches the
/// whole group off), its summary slider, and its own sliders under Options.
struct MacEditorSidebar: View {
    @Bindable var model: EditorModel
    @State private var expanded: Set<EditAdjustment.Group> = [.light, .color]
    @State private var showsOptions: Set<EditAdjustment.Group> = []

    init(model: EditorModel) {
        self.model = model
        #if DEBUG
        if let groups = EditorDebugLaunch.openGroups {
            _expanded = State(initialValue: groups)
            _showsOptions = State(initialValue: groups)
        }
        #endif
    }

    var body: some View {
        List {
            switch model.mode {
            case .adjust: adjust
            case .filters: filters
            case .crop: crop
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private var adjust: some View {
        // Auto Enhance itself is in the toolbar; its strength shows here once applied.
        if model.recipe.auto != nil {
            SliderRow(title: "Auto Enhance", value: Binding(get: { model.recipe.autoIntensity },
                                                            set: { model.recipe.autoIntensity = $0 }),
                      range: 0...1, neutral: 1, isOn: !model.recipe.autoDisabled, onEditingChanged: editing)
                .listRowSeparator(.visible)
        }
        ForEach(EditAdjustment.Group.allCases) { group in
            DisclosureGroup(isExpanded: member(group, of: $expanded)) {
                // Separators only between the groups.
                Group {
                    if let summary = group.summary {
                        // Named by the group's line.
                        slider(summary, style: .summary)
                        if !group.options.isEmpty {
                            DisclosureGroup("Options", isExpanded: member(group, of: $showsOptions)) {
                                ForEach(group.options) { slider($0, style: .option) }
                                    .listRowSeparator(.hidden)
                            }
                        }
                    } else {
                        ForEach(group.options) { slider($0, style: .option) }
                    }
                }
                .listRowSeparator(.hidden)
            } label: {
                MacAdjustGroupHeader(model: model, group: group)
            }
            .listRowSeparator(.visible)
        }
    }

    private func slider(_ adjustment: EditAdjustment, style: SliderRow.Style) -> some View {
        SliderRow(title: adjustment.title, style: style,
                  value: Binding(get: { model.recipe[adjustment] }, set: { model.recipe[adjustment] = $0 }),
                  range: adjustment.range, neutral: 0, isOn: model.recipe.isEnabled(adjustment), onEditingChanged: editing)
    }

    /// Whether `group` is in `set`, as a binding for a disclosure group.
    private func member(_ group: EditAdjustment.Group, of set: Binding<Set<EditAdjustment.Group>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(group) },
                set: { isIn in
                    if isIn { set.wrappedValue.insert(group) } else { set.wrappedValue.remove(group) }
                })
    }

    /// A slider drag is one Undo step.
    private func editing(_ started: Bool) {
        if started { model.beginChange() } else { model.endChange() }
    }

    @ViewBuilder
    private var filters: some View {
        FilterGrid(model: model)
            .listRowSeparator(.visible)
        if model.recipe.filter != .original {
            SliderRow(title: "Intensity", value: $model.recipe.filterIntensity, range: 0...1, neutral: 1,
                      onEditingChanged: editing)
                .listRowSeparator(.visible)
        }
    }

    @ViewBuilder
    private var crop: some View {
        EditorAspectPickers(model: model)
            .listRowSeparator(.visible)
        SliderRow(title: "Straighten", value: $model.recipe.straighten, range: EditRecipe.straightenRange, neutral: 0,
                  format: { String(localized: "\(editorDisplayed($0, scale: 1))°") }, onEditingChanged: editing)
            .listRowSeparator(.visible)
        // Rotate and Flip are in the toolbar.
        Button("Reset Crop and Straighten") { model.resetGeometry() }
            .disabled(!model.hasGeometryChanges)
            .listRowSeparator(.visible)
    }
}

/// An Adjust group's line, as in Photos for Mac: its symbol and name, then Revert (once
/// something in the group changed), Auto (where the group has one) and the checkmark that
/// switches all of the group's sliders off or back on.
private struct MacAdjustGroupHeader: View {
    @Bindable var model: EditorModel
    let group: EditAdjustment.Group
    @ScaledMetric(relativeTo: .caption) private var mark = Metrics.Editor.Scaled.mark

    var body: some View {
        let isChanged = model.canToggle(group)
        let isOn = isChanged && !model.isOff(group)
        HStack {
            Label(group.title, systemImage: group.symbol)
                .font(.headline)
                .foregroundStyle(isChanged && !isOn ? .secondary : .primary)
            Spacer()
            if isChanged {
                Button("Revert \(group.title)", systemImage: "arrow.uturn.backward") {
                    withAnimation(.snappy) { model.revert(group) }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Revert \(group.title)")
            }
            if group.hasAuto {
                // As Photos for Mac draws it: AUTO in a small outlined capsule.
                Button { model.applyAuto(group) } label: {
                    Text("Auto")
                        .textCase(.uppercase)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, mark)
                        .padding(.vertical, mark / 2)
                        .overlay(Capsule().strokeBorder(.secondary))
                }
                .buttonStyle(.plain)
                .disabled(model.autoGroupsInProgress.contains(group) || model.state != .ready)
                .help("Set \(group.title) from this photo")
            }
            Button { model.toggle(group) } label: {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless)
            .disabled(!isChanged)
            .accessibilityLabel(!isChanged ? "\(group.title) Not Set" : isOn ? "Switch \(group.title) Off" : "Switch \(group.title) On")
            .help(isOn ? "Switch the group off (its values are kept)" : "Switch the group on")
        }
    }
}

/// The video editor's Video tab in the Mac sidebar: the sound and the kept length (the trim
/// bar is under the video).
struct MacVideoSidebar: View {
    @Bindable var model: VideoEditorModel

    var body: some View {
        List {
            Toggle("Sound", isOn: Binding(get: { !model.isMuted }, set: { if $0 == model.isMuted { model.toggleMute() } }))
                .listRowSeparator(.visible)
            LabeledContent("Length", value: ViewerFormat.duration(model.trim.length.rounded()))
                .monospacedDigit()
                .listRowSeparator(.visible)
        }
        .listStyle(.plain)
        .disabled(model.state != .ready)
    }
}

/// The filters as a grid of named tiles, as many to a row as fit.
private struct FilterGrid: View {
    @Bindable var model: EditorModel
    @ScaledMetric(relativeTo: .body) private var control = Metrics.Editor.Scaled.control

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 2 * control))]) {
            ForEach(EditFilter.allCases) { filter in
                VStack {
                    FilterTile(filter: filter, image: model.filterThumbnails[filter],
                               isSelected: model.recipe.filter == filter, isRounded: true, selection: .outlined)
                    Text(filter.title)
                        .font(.caption)
                        .foregroundStyle(model.recipe.filter == filter ? .primary : .secondary)
                }
                .onTapGesture { model.selectFilter(filter) }
            }
        }
    }
}

/// One slider of the Mac sidebar: its name and value over a standard slider (Auto Enhance,
/// a filter's intensity, Straighten), a group's summary (the slider and its value on one
/// line), or, under a group's Options, Photos for Mac's bar (`EditorBarSlider`). Values show
/// as Photos for Mac shows them: −1.00…1.00 with two decimals.
private struct SliderRow: View {
    enum Style {
        /// Name and value over a standard slider.
        case standard
        /// A group's summary, named by the group's line: the slider and its value.
        case summary
        /// A slider under a group's Options: Photos for Mac's bar.
        case option
    }

    let title: String
    var style = Style.standard
    @Binding var value: Double
    let range: ClosedRange<Double>
    let neutral: Double
    var format: (Double) -> String = EditorMacValue.text
    /// Switched off (with its group, or Auto Enhance in the toolbar): dimmed, value kept.
    var isOn = true
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        switch style {
        case .standard:
            VStack(alignment: .leading) {
                HStack {
                    Text(title)
                        .foregroundStyle(isOn ? .primary : .secondary)
                    Spacer()
                    number
                }
                .font(.callout)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { value = neutral }
                slider
            }
            .help("Double-click the name to reset")
        case .summary:
            HStack {
                slider
                number
                    .font(.callout)
                    .onTapGesture(count: 2) { value = neutral }
            }
            .help("Double-click the value to reset")
        case .option:
            EditorBarSlider(title: title, value: $value, range: range, neutral: neutral, format: format, isOn: isOn,
                            onEditingChanged: onEditingChanged)
        }
    }

    private var number: some View {
        Text(format(value))
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    /// The fill starts from the neutral value when it lies inside the range (−1…1 from 0);
    /// otherwise from the low end, as a plain slider's does.
    private var fillOrigin: Double? {
        range.lowerBound < neutral && neutral < range.upperBound ? neutral : nil
    }

    private var slider: some View {
        Slider(value: $value, in: range, neutralValue: fillOrigin) {
            Text(title)
        } onEditingChanged: { editing in
            onEditingChanged(editing)
        }
        .labelsHidden()
        .disabled(!isOn)
    }
}

/// Values in the Mac sidebar, as Photos for Mac shows them.
nonisolated enum EditorMacValue {
    /// The stored value with two decimals: "-0.69", "0.00".
    static func text(_ value: Double) -> String {
        // No "-0.00" for a value that rounds to zero.
        let shown = (value * Metrics.Editor.Math.displayScale).rounded() == 0 ? 0 : value
        return shown.formatted(.number.precision(.fractionLength(2)))
    }
}

/// Photos for Mac's adjustment slider under a group's Options: one rounded bar on a subtle
/// fill, the name inside it on the left and the value on the right, a thin marker at the
/// neutral point and a lighter fill from there to the value. No knob: a drag anywhere on the
/// bar moves the value by how far it goes, a double-click resets it, and VoiceOver adjusts it.
/// Its height comes from the text it holds; nothing in it is a typed size.
struct EditorBarSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var neutral: Double = 0
    var format: (Double) -> String = EditorMacValue.text
    var isOn = true
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var width: CGFloat = 0
    /// The value when the current drag began.
    @State private var dragStart: Double?
    @ScaledMetric(relativeTo: .callout) private var mark = Metrics.Editor.Scaled.mark
    @Environment(\.displayScale) private var displayScale

    private var span: Double { range.upperBound - range.lowerBound }

    /// Where `value` lies along the bar, 0…1.
    private func position(_ value: Double) -> Double {
        span > 0 ? (value - range.lowerBound) / span : 0
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: mark, style: .continuous)
        HStack {
            Text(title)
            Spacer()
            Text(format(value))
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(isOn ? .primary : .secondary)
        .padding(.horizontal, 2 * mark)
        .padding(.vertical, mark)
        .background {
            GeometryReader { geometry in
                let neutralX = position(neutral) * geometry.size.width
                let valueX = position(value) * geometry.size.width
                let hairline = 1 / displayScale
                ZStack(alignment: .leading) {
                    Rectangle().fill(.quaternary)
                    Rectangle().fill(.tertiary)
                        .frame(width: abs(valueX - neutralX))
                        .offset(x: min(valueX, neutralX))
                    Rectangle().fill(.secondary)
                        .frame(width: hairline)
                        .offset(x: neutralX - hairline / 2)
                }
            }
            .clipShape(shape)
        }
        .contentShape(shape)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .gesture(
            DragGesture()
                .onChanged { drag in
                    if dragStart == nil {
                        dragStart = value
                        onEditingChanged(true)
                    }
                    guard let start = dragStart, width > 0 else { return }
                    value = clamped(start + drag.translation.width / width * span)
                }
                .onEnded { _ in
                    dragStart = nil
                    onEditingChanged(false)
                }
        )
        .onTapGesture(count: 2) { value = neutral }
        .disabled(!isOn)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            // A tick of the iPhone ruler per step.
            let step = 1 / Metrics.Editor.Math.ticksPerUnit
            switch direction {
            case .increment: value = clamped(value + step)
            case .decrement: value = clamped(value - step)
            @unknown default: break
            }
        }
        .help("Drag to change; double-click to reset")
    }
}
#endif
