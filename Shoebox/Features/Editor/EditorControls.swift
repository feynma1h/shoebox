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
        let ticks = EditorTicks(range: range, step: tickStep)
        if let indices = ticks.indices {
            for index in indices {
                let tickValue = ticks.value(at: index)
                let position = center + direction * CGFloat(tickValue - value) * pointsPerUnit
                guard position > -1, position < length + 1 else { continue }
                let major = ticks.isMajor(index)
                var tickContext = context
                let edge = Metrics.Editor.Math.rulerEndOpacity
                tickContext.opacity = 1 - min(abs(position - center) / center, 1) * (1 - edge)
                tickContext.fill(Path(EditorTicks.rect(at: position, length: major ? tick : tick / 2, depth: depth, axis: axis)),
                                 with: .style(EditorTicks.style(major: major)))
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

/// The tick marks of a scale: one every `step` of `range`, every `ticksPerMajor`th one long.
/// The ruler slides them under its centre line; the Mac's bar sliders draw them still, above the bar.
struct EditorTicks {
    let range: ClosedRange<Double>
    let step: Double

    /// The ticks' indices within the range (tick `i` stands at `i × step`).
    var indices: ClosedRange<Int>? {
        guard step > 0 else { return nil }
        let first = (range.lowerBound / step).rounded(.up)
        let last = (range.upperBound / step).rounded(.down)
        return first <= last ? Int(first)...Int(last) : nil
    }

    func value(at index: Int) -> Double { Double(index) * step }

    func isMajor(_ index: Int) -> Bool { index % Metrics.Editor.Math.ticksPerMajor == 0 }

    /// A tick one point wide at `position` along `axis`, `length` long, standing on the far edge
    /// (the bottom, or the trailing edge) of a strip `depth` deep.
    static func rect(at position: CGFloat, length: CGFloat, depth: CGFloat, axis: Axis) -> CGRect {
        axis == .horizontal ? CGRect(x: position - 0.5, y: depth - length, width: 1, height: length)
            : CGRect(x: depth - length, y: position - 0.5, width: length, height: 1)
    }

    /// Long ticks in the primary style, short ones in the secondary; one level fainter each
    /// when the scale isn't lit (a Mac bar slider not under the pointer).
    static func style(major: Bool, isLit: Bool = true) -> AnyShapeStyle {
        switch (major, isLit) {
        case (true, true): AnyShapeStyle(.primary)
        case (false, true): AnyShapeStyle(.secondary)
        case (true, false): AnyShapeStyle(.tertiary)
        case (false, false): AnyShapeStyle(.quaternary)
        }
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

/// One filter's preview, `side` × `side` (or filling a square when `side` is nil); the picked
/// tile's rim and shadow are drawn outside that square.
struct FilterTile: View {
    /// How the picked tile stands out.
    enum Selection {
        /// Raised on a white rim with a soft shadow, over its neighbours (Photos' filter strip).
        case raised
        /// A white outline (the Mac's filter list, as Photos for Mac marks the picked style).
        case outlined
    }

    let filter: EditFilter
    let image: CGImage?
    let isSelected: Bool
    var side: CGFloat?
    /// Rounds the tile's corners (the Mac's list); strip tiles are square so neighbours meet edge to edge.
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
                        .strokeBorder(.white, lineWidth: metrics.mark / 2)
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
/// Photos for Mac's sidebar: the panel's name in capitals over a divider, then the tools of the
/// current mode. Adjust is a column of collapsible groups (Light, Color, Black & White, White
/// Balance, …): the group's line (name, then Revert once something in it changed, Auto where it
/// makes sense, and a checkmark that switches the whole group off), its preview strip (Light,
/// Color, Black & White) or summary bar, and its own bars under Options. Groups are divided only
/// while the groups on both sides of the line are closed, as in Photos.
///
/// A scroll view rather than a `List`: a list row tracks a mouse-down itself before SwiftUI sees
/// it, so a bar lost the start of a quick drag, and a drag starting off a bar's text went to the
/// row instead.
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
        MacSidebarPanel(title: model.mode.title) {
            switch model.mode {
            case .adjust: adjust
            case .filters: MacFilterList(model: model, onEditingChanged: editing)
            case .crop: MacCropTools(model: model, onEditingChanged: editing)
            }
        }
    }

    private let groups = EditAdjustment.Group.allCases

    @ViewBuilder
    private var adjust: some View {
        // Auto Enhance itself is in the toolbar; its strength shows here once applied.
        if model.recipe.auto != nil {
            EditorBarSlider(title: "Auto Enhance", value: $model.recipe.autoIntensity, range: 0...1, neutral: 1,
                            isOn: !model.recipe.autoDisabled, onEditingChanged: editing)
            if let first = groups.first, !expanded.contains(first) { Divider() }
        }
        ForEach(groups.indices, id: \.self) { index in
            let group = groups[index]
            if index > 0, !expanded.contains(group), !expanded.contains(groups[index - 1]) { Divider() }
            DisclosureGroup(isExpanded: member(group, of: $expanded)) {
                VStack(alignment: .leading) { content(of: group) }
            } label: {
                MacAdjustGroupHeader(model: model, group: group)
            }
        }
    }

    @ViewBuilder
    private func content(of group: EditAdjustment.Group) -> some View {
        if let summary = group.summary {
            if group.hasPreviewStrip {
                MacPreviewStrip(model: model, adjustment: summary, onEditingChanged: editing)
            } else {
                bar(summary)
            }
            if !group.options.isEmpty {
                DisclosureGroup("Options", isExpanded: member(group, of: $showsOptions)) {
                    VStack { ForEach(group.options) { bar($0) } }
                }
            }
        } else {
            ForEach(group.options) { bar($0) }
        }
    }

    private func bar(_ adjustment: EditAdjustment) -> some View {
        EditorBarSlider(title: adjustment.title,
                        value: Binding(get: { model.recipe[adjustment] }, set: { model.recipe[adjustment] = $0 }),
                        range: adjustment.range, isOn: model.recipe.isEnabled(adjustment), onEditingChanged: editing)
    }

    /// Whether `group` is in `set`, as a binding for a disclosure group.
    private func member(_ group: EditAdjustment.Group, of set: Binding<Set<EditAdjustment.Group>>) -> Binding<Bool> {
        Binding(get: { set.wrappedValue.contains(group) },
                set: { isIn in
                    withAnimation(.snappy) {
                        if isIn { set.wrappedValue.insert(group) } else { set.wrappedValue.remove(group) }
                    }
                })
    }

    /// A drag is one Undo step.
    private func editing(_ started: Bool) {
        if started { model.beginChange() } else { model.endChange() }
    }
}

private extension EditAdjustment.Group {
    /// Photos for Mac shows these groups' summary as a strip of previews.
    var hasPreviewStrip: Bool { self == .light || self == .color || self == .blackAndWhite }
}

/// One panel of the Mac sidebar, as Photos for Mac draws it: its name in capitals with the
/// panel's only fixed divider under it, then its tools, scrolling.
private struct MacSidebarPanel<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading) {
                Text(title)
                    .textCase(.uppercase)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                Divider()
            }
            .padding([.horizontal, .top])
            ScrollView {
                VStack(alignment: .leading) { content }
                    .padding()
            }
        }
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
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, mark)
                        // Half as much above and below, so the capsule sits lower than the line's text.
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

/// Photos for Mac's preview strip under the Light, Color and Black & White headers: the photo
/// rendered at evenly spaced points across the group's range, side by side, as many as fit at
/// the photo's own shape, with a thin white line at the value. A click or drag anywhere on it
/// sets the value under the pointer. The previews are rendered off the main actor from the
/// filter tiles' small picture, so the sidebar never waits for them.
private struct MacPreviewStrip: View {
    @Bindable var model: EditorModel
    let adjustment: EditAdjustment
    var onEditingChanged: (Bool) -> Void

    @State private var width: CGFloat = 0
    @State private var previews: [CGImage] = []
    @State private var isDragging = false
    @ScaledMetric(relativeTo: .body) private var control = Metrics.Editor.Scaled.control
    @ScaledMetric(relativeTo: .body) private var mark = Metrics.Editor.Scaled.mark

    private var range: ClosedRange<Double> { adjustment.range }
    private var span: Double { range.upperBound - range.lowerBound }
    private var value: Double { model.recipe[adjustment] }
    private var isOn: Bool { model.recipe.isEnabled(adjustment) }

    /// The photo's shape as shown (turned and cropped), width ÷ height.
    private var aspect: CGFloat {
        let canvas = model.canvasSize
        let crop = model.recipe.crop ?? .full
        let height = canvas.height * crop.height
        return height > 0 ? canvas.width * crop.width / height : 1
    }

    /// As many previews as fit at the photo's shape, at the strip's height.
    private var count: Int {
        guard width > 0, aspect > 0 else { return 0 }
        return max(1, Int((width / (control * aspect)).rounded()))
    }

    /// The middle of each preview's share of the range.
    private var values: [Double] {
        (0..<count).map { range.lowerBound + (Double($0) + 0.5) / Double(count) * span }
    }

    /// What the previews depend on: not the strip's own value, which only moves the line.
    private struct RenderKey: Equatable {
        var values: [Double]
        var recipe: EditRecipe
        var source: ObjectIdentifier?
    }

    private var renderKey: RenderKey {
        var recipe = model.recipe
        recipe[adjustment] = 0
        return RenderKey(values: values, recipe: recipe, source: model.thumbnailSource.map(ObjectIdentifier.init))
    }

    private func position(_ value: Double) -> Double { span > 0 ? (value - range.lowerBound) / span : 0 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: mark, style: .continuous)
        let line = mark / 2
        HStack(spacing: 0) {
            ForEach(previews.indices, id: \.self) { index in
                Color.clear
                    .overlay {
                        Image(decorative: previews[index], scale: 1)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipped()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: control)
        .background(.quinary)
        .clipShape(shape)
        .saturation(isOn ? 1 : 0)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(.white)
                .frame(width: line)
                .shadow(radius: line)
                .offset(x: min(max(position(value) * width - line / 2, 0), max(0, width - line)))
        }
        .contentShape(shape)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if !isDragging {
                        isDragging = true
                        onEditingChanged(true)
                    }
                    guard width > 0 else { return }
                    var next = range.lowerBound + min(max(drag.location.x / width, 0), 1) * span
                    // Snaps to neutral within half a tick of it, as the rulers do.
                    if abs(next) < 1 / Metrics.Editor.Math.ticksPerUnit / 2 { next = 0 }
                    model.recipe[adjustment] = next
                }
                .onEnded { _ in
                    isDragging = false
                    onEditingChanged(false)
                }
        )
        .disabled(!isOn)
        .task(id: renderKey) {
            let images = await model.previews(of: adjustment, at: renderKey.values)
            if !Task.isCancelled, !images.isEmpty { previews = images }
        }
        .accessibilityElement()
        .accessibilityLabel(adjustment.title)
        .accessibilityValue(EditorMacValue.text(value))
        .accessibilityAdjustableAction { direction in
            let step = 1 / Metrics.Editor.Math.ticksPerUnit
            switch direction {
            case .increment: model.recipe[adjustment] = value + step
            case .decrement: model.recipe[adjustment] = value - step
            @unknown default: break
            }
        }
        .help("Click or drag to set \(adjustment.title)")
    }
}

/// The filters as Photos for Mac lists its styles: the photo with each filter, its name beside
/// it, the picked one outlined in white on a highlighted row; the picked filter's intensity above.
private struct MacFilterList: View {
    @Bindable var model: EditorModel
    var onEditingChanged: (Bool) -> Void
    @ScaledMetric(relativeTo: .body) private var control = Metrics.Editor.Scaled.control
    @ScaledMetric(relativeTo: .body) private var mark = Metrics.Editor.Scaled.mark

    var body: some View {
        EditorBarSlider(title: "Intensity", value: $model.recipe.filterIntensity, range: 0...1, neutral: 1,
                        isOn: model.recipe.filter != .original, onEditingChanged: onEditingChanged)
        VStack(spacing: 0) {
            ForEach(EditFilter.allCases) { filter in
                row(filter)
            }
        }
    }

    private func row(_ filter: EditFilter) -> some View {
        let isSelected = model.recipe.filter == filter
        return Button { model.selectFilter(filter) } label: {
            HStack {
                FilterTile(filter: filter, image: model.filterThumbnails[filter], isSelected: isSelected,
                           side: control, isRounded: true, selection: .outlined)
                    .accessibilityHidden(true)
                Text(filter.title)
                Spacer()
            }
            .padding(mark)
            .background {
                if isSelected {
                    // Concentric with the tile's corners, the padding further out.
                    RoundedRectangle(cornerRadius: 2 * mark + mark, style: .continuous)
                        .fill(.quaternary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Crop's tools, in Photos for Mac's order and without dividers: Straighten as a bar (in degrees),
/// Flip, then the aspect ratios as a list, each with an outline of its own shape, and the
/// portrait / landscape switch beside their heading. (Rotate is in the toolbar.)
private struct MacCropTools: View {
    @Bindable var model: EditorModel
    var onEditingChanged: (Bool) -> Void
    @ScaledMetric(relativeTo: .body) private var mark = Metrics.Editor.Scaled.mark

    var body: some View {
        EditorBarSlider(title: "Straighten", value: $model.recipe.straighten, range: EditRecipe.straightenRange,
                        tickStep: 1, format: { String(localized: "\(editorDisplayed($0, scale: 1))°") },
                        onEditingChanged: onEditingChanged)
        Button { withAnimation(.snappy) { model.flip() } } label: {
            Label("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, mark)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Flip the photo horizontally")
        HStack {
            Label("Aspect", systemImage: "aspectratio")
            Spacer()
            Picker("Orientation", selection: Binding(get: { model.recipe.cropPortrait }, set: { portrait in
                withAnimation(.snappy) { model.setAspect(model.recipe.cropAspect, portrait: portrait) }
            })) {
                Image(systemName: "rectangle.portrait").accessibilityLabel("Portrait").tag(true)
                Image(systemName: "rectangle").accessibilityLabel("Landscape").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!model.recipe.cropAspect.hasOrientation)
            .help("Portrait or landscape")
        }
        VStack(spacing: 0) {
            ForEach(CropAspect.allCases) { aspect in
                row(aspect)
            }
        }
        Button("Reset Crop and Straighten") { withAnimation(.snappy) { model.resetGeometry() } }
            .disabled(!model.hasGeometryChanges)
    }

    private func row(_ aspect: CropAspect) -> some View {
        let isSelected = model.recipe.cropAspect == aspect
        let portrait = model.recipe.cropPortrait
        return Button { withAnimation(.snappy) { model.setAspect(aspect) } } label: {
            HStack {
                Image(systemName: "checkmark")
                    .foregroundStyle(.tint)
                    .opacity(isSelected ? 1 : 0)
                CropAspectIcon(ratio: aspect.pixelRatio(canvas: model.canvasSize, portrait: portrait))
                Text(aspect.title(portrait: portrait))
                Spacer()
            }
            // Photos for Mac spaces the ratios as far apart as its other rows.
            .padding(.vertical, mark)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension CropAspect {
    /// The ratio as the list shows it: "4:3", or "3:4" in portrait.
    func title(portrait: Bool) -> String {
        guard portrait, hasOrientation else { return title }
        let sides = title.split(separator: ":")
        return sides.count == 2 ? "\(sides[1]):\(sides[0])" : title
    }
}

/// An aspect ratio's icon: an outline of exactly that shape (SF Symbols only cover a few),
/// fitted into the box of a symbol at the row's text size, so it grows with the text.
/// Freeform's is dashed.
private struct CropAspectIcon: View {
    /// Width ÷ height; nil for freeform.
    let ratio: Double?

    var body: some View {
        Image(systemName: "square")
            .hidden()
            .overlay {
                GeometryReader { geometry in
                    let box = geometry.size
                    let shape = CGFloat(ratio ?? 1)
                    let size = shape * box.height >= box.width
                        ? CGSize(width: box.width, height: box.width / shape)
                        : CGSize(width: box.height * shape, height: box.height)
                    outline
                        .frame(width: size.width, height: size.height)
                        .position(x: box.width / 2, y: box.height / 2)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var outline: some View {
        if ratio == nil {
            Rectangle().strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        } else {
            Rectangle().strokeBorder(lineWidth: 1)
        }
    }
}

/// The video editor's Video tab in the Mac sidebar: the sound and the kept length (the trim
/// bar is under the video).
struct MacVideoSidebar: View {
    @Bindable var model: VideoEditorModel

    var body: some View {
        MacSidebarPanel(title: VideoEditorModel.Tab.video.title) {
            Toggle("Sound", isOn: Binding(get: { !model.isMuted }, set: { if $0 == model.isMuted { model.toggleMute() } }))
            LabeledContent("Length", value: ViewerFormat.duration(model.trim.length.rounded()))
                .monospacedDigit()
        }
        .disabled(model.state != .ready)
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

/// Photos for Mac's slider (Options, Straighten, strengths): a scale of ticks over one rounded
/// bar, the name inside the bar on the left and the value on the right. No knob: a line in the
/// accent colour stands at the value, with a lighter trail of the accent colour back to neutral
/// (or, for a strength, from its low end). A drag that starts anywhere on the scale or the bar
/// moves the value by how far it goes, and snaps to neutral within half a tick of it; a
/// double-click resets it; VoiceOver adjusts it a tick at a time. The ticks are spread over the
/// bar's width at `tickStep` apart (the iPhone rulers' ticks); the scale lights up under the
/// pointer. Every size comes from the text it holds.
struct EditorBarSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var neutral: Double
    /// The value between two ticks of the scale, and one VoiceOver step.
    var tickStep: Double
    var format: (Double) -> String
    var isOn: Bool
    var onEditingChanged: (Bool) -> Void

    /// The bar's width.
    @State private var width: CGFloat = 0
    /// The value when the current drag began.
    @State private var dragStart: Double?
    @State private var isHovered = false
    @ScaledMetric(relativeTo: .callout) private var mark = Metrics.Editor.Scaled.mark

    init(title: String, value: Binding<Double>, range: ClosedRange<Double>, neutral: Double = 0,
         tickStep: Double = 1 / Metrics.Editor.Math.ticksPerUnit, format: @escaping (Double) -> String = EditorMacValue.text,
         isOn: Bool = true, onEditingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.title = title
        self._value = value
        self.range = range
        self.neutral = neutral
        self.tickStep = tickStep
        self.format = format
        self.isOn = isOn
        self.onEditingChanged = onEditingChanged
    }

    private var span: Double { range.upperBound - range.lowerBound }

    /// Where `value` lies along the bar, 0…1.
    private func position(_ value: Double) -> Double {
        span > 0 ? (value - range.lowerBound) / span : 0
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Where the trail starts: neutral when it lies inside the range (−1…1 from 0), otherwise
    /// the low end (a strength fills from 0).
    private var origin: Double {
        range.lowerBound < neutral && neutral < range.upperBound ? neutral : range.lowerBound
    }

    var body: some View {
        VStack(spacing: mark / 2) {
            EditorBarScale(ticks: EditorTicks(range: range, step: tickStep), isLit: isOn && (isHovered || dragStart != nil))
                .frame(height: 2 * mark)
            bar
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if dragStart == nil {
                        dragStart = value
                        onEditingChanged(true)
                    }
                    guard let start = dragStart, width > 0 else { return }
                    var next = clamped(start + drag.translation.width / width * span)
                    if abs(next - neutral) < tickStep / 2 { next = neutral }
                    value = next
                }
                .onEnded { _ in
                    dragStart = nil
                    onEditingChanged(false)
                }
        )
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            onEditingChanged(true)
            value = neutral
            onEditingChanged(false)
        })
        .disabled(!isOn)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = clamped(value + tickStep)
            case .decrement: value = clamped(value - tickStep)
            @unknown default: break
            }
        }
        .help("Drag to change; double-click to reset")
    }

    private var bar: some View {
        let shape = RoundedRectangle(cornerRadius: mark, style: .continuous)
        let line = mark / 2
        return HStack {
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
                let width = geometry.size.width
                let originX = position(origin) * width
                let valueX = position(value) * width
                ZStack(alignment: .leading) {
                    Rectangle().fill(.quaternary)
                    Rectangle().fill(isOn ? AnyShapeStyle(.tint.tertiary) : AnyShapeStyle(.quaternary))
                        .frame(width: abs(valueX - originX))
                        .offset(x: min(valueX, originX))
                    Rectangle().fill(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(width: line)
                        .offset(x: min(max(valueX - line / 2, 0), max(0, width - line)))
                }
            }
            .clipShape(shape)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

/// The scale over a bar slider: the ticks spread over its width, standing on its bottom edge.
/// Where they would crowd closer than a mark (Straighten's degrees in a narrow sidebar), only
/// the long ones are drawn.
private struct EditorBarScale: View {
    let ticks: EditorTicks
    var isLit: Bool
    @ScaledMetric(relativeTo: .callout) private var mark = Metrics.Editor.Scaled.mark

    var body: some View {
        Canvas { context, size in
            let range = ticks.range
            let span = range.upperBound - range.lowerBound
            guard span > 0, let indices = ticks.indices else { return }
            let pitch = size.width * ticks.step / span
            for index in indices {
                let major = ticks.isMajor(index)
                if !major, pitch < mark { continue }
                let x = (ticks.value(at: index) - range.lowerBound) / span * size.width
                let position = min(max(x, 0.5), size.width - 0.5)
                let rect = EditorTicks.rect(at: position, length: major ? size.height : size.height / 2,
                                            depth: size.height, axis: .horizontal)
                context.fill(Path(rect), with: .style(EditorTicks.style(major: major, isLit: isLit)))
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
