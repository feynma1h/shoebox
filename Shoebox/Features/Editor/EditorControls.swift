import SwiftUI

// MARK: - Ruler

/// Photos' value ruler: tick marks that slide under a fixed centre line. Horizontal under
/// the iPhone controls; vertical at the screen's edge in the iPad side layout, where (as in
/// Photos) higher values lie above the centre line, so the ticks follow the finger and a
/// drag downwards raises the value.
struct EditorRuler: View {
    enum Axis { case horizontal, vertical }

    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    @Binding var value: Double
    var range: ClosedRange<Double>
    /// Points of drag per unit of value.
    var pointsPerUnit: CGFloat
    /// Value between two ticks; every fifth tick is long (every tenth on the vertical ruler).
    var tickStep: Double
    /// Where the ruler snaps and shows its dot (0 for sliders, also 0 for straighten).
    var neutral: Double = 0
    var axis = Axis.horizontal
    /// The vertical ruler's centre line is yellow while its tool is in use, grey otherwise.
    var isActive = true
    /// True when a drag starts, false when it ends (one Undo step per drag).
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragStart: Double?
    @State private var snaps = 0

    /// Width of the vertical ruler: the centre line's length.
    static let verticalWidth: CGFloat = 28

    var body: some View {
        Group {
            switch axis {
            case .horizontal:
                Canvas { context, size in drawHorizontal(in: &context, size: size) }
                    .frame(height: 36)
            case .vertical:
                Canvas { context, size in drawVertical(in: &context, size: size) }
                    .frame(width: Self.verticalWidth)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { drag in
                    if dragStart == nil {
                        dragStart = value
                        onEditingChanged(true)
                    }
                    guard let start = dragStart else { return }
                    var next = switch axis {
                    case .horizontal: start - Double(drag.translation.width / pointsPerUnit)
                    case .vertical: start + Double(drag.translation.height / pointsPerUnit)
                    }
                    next = min(max(next, range.lowerBound), range.upperBound)
                    if abs(next - neutral) < tickStep * 0.6 { next = neutral }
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
        .accessibilityValue(Text("\(Int((value * 100).rounded()))"))
        .accessibilityAdjustableAction { direction in
            let step = tickStep * 5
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

    private func drawHorizontal(in context: inout GraphicsContext, size: CGSize) {
        let center = size.width / 2
        guard let indices = tickIndices else { return }
        for index in indices {
            let tick = Double(index) * tickStep
            let x = center + CGFloat(tick - value) * pointsPerUnit
            guard x > -2, x < size.width + 2 else { continue }
            let major = index % 5 == 0
            let height: CGFloat = major ? 16 : 9
            let fade = 1 - min(abs(x - center) / (size.width / 2), 1) * 0.75
            let rect = CGRect(x: x - 0.5, y: size.height - height - 4, width: 1, height: height)
            context.fill(Path(rect), with: .color(ink.opacity((major ? 0.8 : 0.45) * fade)))
            if abs(tick - neutral) < tickStep / 2 {
                let dot = CGRect(x: x - 2, y: size.height - 26, width: 4, height: 4)
                context.fill(Path(ellipseIn: dot), with: .color(ink.opacity(0.9 * fade)))
            }
        }
        let indicator = CGRect(x: center - 1, y: size.height - 28, width: 2, height: 26)
        context.fill(Path(roundedRect: indicator, cornerRadius: 1), with: .color(.yellow))
    }

    /// Photos on iPad: 14 pt ticks at the trailing edge, a darker one every tenth, the
    /// neutral dot before its tick, and a 28 pt centre line.
    private func drawVertical(in context: inout GraphicsContext, size: CGSize) {
        let center = size.height / 2
        let tickLength: CGFloat = 14
        guard let indices = tickIndices else { return }
        for index in indices {
            let tick = Double(index) * tickStep
            let y = center - CGFloat(tick - value) * pointsPerUnit
            guard y > -2, y < size.height + 2 else { continue }
            let major = index % 10 == 0
            let fade = 1 - min(abs(y - center) / (size.height / 2), 1) * 0.85
            let rect = CGRect(x: size.width - tickLength, y: y - 0.75, width: tickLength, height: 1.5)
            context.fill(Path(rect), with: .color(ink.opacity((major ? 0.75 : 0.3) * fade)))
            if abs(tick - neutral) < tickStep / 2 {
                let dot = CGRect(x: size.width - tickLength - 8, y: y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: dot), with: .color(ink.opacity(0.35 * fade)))
            }
        }
        let indicator = CGRect(x: 0, y: center - 1, width: size.width, height: 2)
        context.fill(Path(roundedRect: indicator, cornerRadius: 1),
                     with: .color(isActive ? .yellow : ink.opacity(0.4)))
    }
}

// MARK: - Adjust (iOS)

/// The Adjust tool on iPhone and iPad: the selected tool's name, the dial of
/// round tool buttons (scrolls; the centred one is selected) and the ruler.
struct AdjustToolDial: View {
    @Bindable var model: EditorModel
    @State private var scrolledID: String?

    private var tool: EditorTool { model.selectedTool }
    /// From the dial's frame to the ruler (the ruler's ticks end 32 pt below its top).
    static let rulerSpacing: CGFloat = 63.5 - 32 - (ToolButton.size + 4) / 2

    /// Photos: 26.3 pt from the bottom of the name pill to the top of the round buttons.
    static let nameGap: CGFloat = 26.3

    var body: some View {
        VStack(spacing: 10) {
            nameSlot
            GeometryReader { geometry in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(EditorTool.all) { tool in
                            ToolButton(tool: tool, value: model.value(of: tool), isSelected: tool == self.tool,
                                       isOff: model.isOff(tool), isBusy: tool == .auto && model.isComputingAuto)
                                .id(tool.id)
                                .onTapGesture { tap(tool) }
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, max(0, (geometry.size.width - ToolButton.size) / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $scrolledID, anchor: .center)
            }
            .frame(height: ToolButton.size + 4)
            .onChange(of: scrolledID) { _, id in
                if let id, let tool = EditorTool.all.first(where: { $0.id == id }) { model.selectedTool = tool }
            }
            .onAppear { scrolledID = tool.id }
            .onChange(of: model.selectedTool) { _, tool in
                if scrolledID != tool.id { scrolledID = tool.id }
            }

            EditorRuler(value: Binding(get: { model.value(of: tool) }, set: { model.setValue($0, for: tool) }),
                        range: tool.range, pointsPerUnit: 160, tickStep: 0.05,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                // Photos: the buttons' centre 63.5 pt above the bottom of the ruler's ticks.
                .padding(.top, AdjustToolDial.rulerSpacing - 10)
                .opacity(rulerIsDimmed ? 0.35 : 1)
                .disabled(rulerIsDimmed)
        }
    }

    /// The tool's name in Photos' pill. It keeps the height of the plain caption it replaced, so the
    /// panel stays the same size, and rises from there to Photos' distance over the buttons, where it
    /// may lie over the picture's lower edge as it does in Photos.
    private var nameSlot: some View {
        Text(verbatim: "A")
            .font(.footnote.weight(.semibold))
            .hidden()
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
                EditorNamePill(title: tool.title, fill: .frosted)
                    .fixedSize()
                    // The caption sat 10 pt over the dial's frame, which has 2 pt above the buttons.
                    .offset(y: -(Self.nameGap - 10 - 2))
                    .animation(nil, value: tool)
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

/// A round tool button: icon, or the value while selected; a ring shows how far it is set.
struct ToolButton: View {
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    static let size: CGFloat = 52

    let tool: EditorTool
    let value: Double
    let isSelected: Bool
    /// Switched off: the icon dimmed instead of the value, no ring.
    var isOff = false
    var isBusy = false
    /// 50 pt in the iPad side layout.
    var diameter: CGFloat = ToolButton.size

    private var fraction: Double {
        let span = max(abs(tool.range.lowerBound), abs(tool.range.upperBound))
        return span > 0 ? min(abs(value) / span, 1) : 0
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(ink.opacity(isSelected ? 0.16 : 0.08))
            Circle()
                .stroke(ink.opacity(isSelected ? 0.7 : 0.25), lineWidth: 1)
            if fraction > 0, !isOff {
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(.yellow, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .scaleEffect(x: value < 0 ? -1 : 1)
                    .padding(1.5)
            }
            if isBusy {
                ProgressView().controlSize(.small)
            } else if isSelected, abs(value) > 0.004, tool != .auto, !isOff {
                Text("\(Int((value * 100).rounded()))")
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
            } else {
                Image(systemName: tool.symbol)
                    .font(.system(size: 18))
                    .foregroundStyle(isOff ? ink.opacity(0.35) : tool == .auto && value > 0 ? .yellow : ink)
            }
        }
        .foregroundStyle(ink)
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .accessibilityElement()
        .accessibilityLabel(tool.title)
        .accessibilityValue(isOff ? Text("Off") : Text("\(Int((value * 100).rounded()))"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint(isSelected && abs(value) > 0.004 ? Text(isOff ? "Tap to switch on" : "Tap to switch off") : Text(""))
    }
}

// MARK: - Filters (iOS)

struct FilterStrip: View {
    @Bindable var model: EditorModel
    @State private var scrolledID: String?

    /// Photos' iPhone strip: 52 pt tiles that touch, the picked one raised by its rim.
    static let tile: CGFloat = 52
    /// Room above and below the tiles for the picked tile's rim and shadow and the Original tile's dot,
    /// so the scroll view doesn't clip them.
    static let overhang: CGFloat = max(FilterTile.rim + 2 * FilterTile.shadowRadius, EditorOriginalDot.reach) + 1
    static var height: CGFloat { tile + 2 * overhang }
    /// Photos: 34.5 pt from the bottom of the name to the top of the tiles.
    static let nameSpacing: CGFloat = 34.5 - overhang
    /// Photos: 37.3 pt from the bottom of the tiles to the bottom of the ruler's ticks, which
    /// end 32 pt below the ruler's top; the ruler's top reaches into the tiles' overhang.
    static let rulerSpacing: CGFloat = 37.3 - 32 - overhang

    var body: some View {
        VStack(spacing: 10) {
            EditorNamePill(title: model.recipe.filter.title)
                .padding(.bottom, Self.nameSpacing - 10)
            GeometryReader { geometry in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 0) {
                        ForEach(EditFilter.allCases) { filter in
                            FilterTile(filter: filter, image: model.filterThumbnails[filter],
                                       isSelected: model.recipe.filter == filter, side: Self.tile,
                                       stripEnd: filter == EditFilter.allCases.first ? .leading
                                           : filter == EditFilter.allCases.last ? .trailing : nil)
                                .editorOriginalDot(filter == .original, edge: .top)
                                .editorStripTaper(axis: .horizontal, pitch: Self.tile)
                                // The picked tile's rim lies over its neighbours' edges.
                                .zIndex(model.recipe.filter == filter ? 1 : 0)
                                .id(filter.id)
                                .onTapGesture {
                                    withAnimation(.snappy) { scrolledID = filter.id }
                                    model.selectFilter(filter)
                                }
                        }
                    }
                    .padding(.vertical, Self.overhang)
                    .scrollTargetLayout()
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, max(0, (geometry.size.width - Self.tile) / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $scrolledID, anchor: .center)
                // Scrolling through the filters picks each one in turn: one Undo step per scroll.
                .onScrollPhaseChange { old, new in
                    if old == .idle, new != .idle { model.beginChange() }
                    if old != .idle, new == .idle { model.endChange() }
                }
            }
            .frame(height: Self.height)
            .editorStripFade(axis: .horizontal)
            .onChange(of: scrolledID) { _, id in
                if let id, let filter = EditFilter(rawValue: id), filter != model.recipe.filter { model.selectFilter(filter) }
            }
            .onAppear { scrolledID = model.recipe.filter.id }
            .onChange(of: model.recipe.filter) { _, filter in
                if scrolledID != filter.id { scrolledID = filter.id }
            }

            EditorRuler(value: $model.recipe.filterIntensity, range: 0...1, pointsPerUnit: 240, tickStep: 0.05, neutral: 1,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                .padding(.top, Self.rulerSpacing - 10)
                .opacity(model.recipe.filter == .original ? 0 : 1)
                .disabled(model.recipe.filter == .original)
        }
    }
}

/// One filter's preview. It lays out at `side` × `side` whatever the arrangement (a row on iPhone, a column
/// on iPad, a grid on the Mac); the picked tile's rim and shadow are drawn outside that square.
struct FilterTile: View {
    /// How the picked tile stands out.
    enum Selection {
        /// Raised on a white rim with a soft shadow, over its neighbours (Photos' filter strip).
        case raised
        /// A yellow outline (the Mac's filter grid).
        case outlined
    }

    /// Width of the picked tile's white rim, outside the tile's square.
    static let rim: CGFloat = 3
    static let shadowRadius: CGFloat = 4

    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    let filter: EditFilter
    let image: CGImage?
    let isSelected: Bool
    let side: CGFloat
    /// The tiles' own rounding; Photos' strip tiles are square so neighbours meet edge to edge.
    var cornerRadius: CGFloat = 0
    /// The end of a strip this tile closes, if any: its two outer corners are rounded, as the
    /// ends of Photos' strip are.
    var stripEnd: Edge? = nil
    var selection: Selection = .raised

    static let stripEndRadius: CGFloat = 3.5

    private var isRaised: Bool { isSelected && selection == .raised }
    private var radius: CGFloat { isRaised ? max(cornerRadius, 4) : cornerRadius }

    private var shape: UnevenRoundedRectangle {
        var radii = RectangleCornerRadii(topLeading: radius, bottomLeading: radius,
                                         bottomTrailing: radius, topTrailing: radius)
        if !isRaised, let stripEnd {
            let end = max(radius, Self.stripEndRadius)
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
        ZStack {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(ink.opacity(0.1))
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .background {
            if isRaised {
                RoundedRectangle(cornerRadius: radius + Self.rim, style: .continuous)
                    .fill(.white)
                    .padding(-Self.rim)
                    .shadow(color: .black.opacity(0.4), radius: Self.shadowRadius)
            }
        }
        .overlay {
            if isSelected && selection == .outlined {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.yellow, lineWidth: 2)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel(filter.title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Crop (iOS)

struct CropToolbar: View {
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    @Bindable var model: EditorModel
    @Binding var showsAspects: Bool

    var body: some View {
        HStack(spacing: 22) {
            Button("Rotate", systemImage: "rotate.left") { withAnimation(.snappy) { model.rotateLeft() } }
            Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                model.flip()
            }
            Spacer()
            Button("Aspect Ratio", systemImage: "aspectratio") { withAnimation(.snappy) { showsAspects.toggle() } }
                .foregroundStyle(showsAspects || model.recipe.cropAspect != .freeform ? .yellow : ink)
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .foregroundStyle(ink)
        .buttonStyle(.plain)
    }
}

struct CropBottomControls: View {
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    @Bindable var model: EditorModel
    let showsAspects: Bool

    var body: some View {
        if showsAspects {
            VStack(spacing: 14) {
                if model.recipe.cropAspect.hasOrientation {
                    HStack(spacing: 14) {
                        orientationButton(portrait: true)
                        orientationButton(portrait: false)
                    }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(CropAspect.allCases) { aspect in
                            let selected = model.recipe.cropAspect == aspect
                            Button(aspect.title) { withAnimation(.snappy) { model.setAspect(aspect) } }
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(selected ? ink.opacity(0.22) : Color.clear, in: Capsule())
                                .foregroundStyle(selected ? ink : ink.opacity(0.75))
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .scrollIndicators(.hidden)
            }
        } else {
            VStack(spacing: 10) {
                // Photos names the tool in its frosted pill over the picture's edge; the pill keeps
                // the plain caption's height so the panel stays the same size.
                Text(verbatim: "A")
                    .font(.footnote.weight(.semibold))
                    .hidden()
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .bottom) {
                        EditorNamePill(title: "Straighten  \(Int(model.recipe.straighten.rounded()))°", fill: .frosted)
                            .monospacedDigit()
                            .fixedSize()
                    }
                EditorRuler(value: $model.recipe.straighten, range: -45...45, pointsPerUnit: 6, tickStep: 1,
                            onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
            }
        }
    }

    private func orientationButton(portrait: Bool) -> some View {
        let selected = model.recipe.cropPortrait == portrait
        return Button(portrait ? "Portrait" : "Landscape", systemImage: portrait ? "rectangle.portrait" : "rectangle") {
            withAnimation(.snappy) { model.setAspect(model.recipe.cropAspect, portrait: portrait) }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .frame(width: 40, height: 32)
        .background(selected ? ink.opacity(0.22) : Color.clear, in: Capsule())
        .foregroundStyle(ink)
        .buttonStyle(.plain)
    }
}

// MARK: - Mac sidebar

#if os(macOS)
/// Photos for Mac style: the tools of the current mode as a column of controls.
struct MacEditorSidebar: View {
    @Bindable var model: EditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                switch model.mode {
                case .adjust: adjust
                case .filters: filters
                case .crop: crop
                }
            }
            .padding(16)
        }
        .scrollIndicators(.automatic)
        .background(.background.secondary)
    }

    @ViewBuilder
    private var adjust: some View {
        Group {
            if model.recipe.isAutoActive {
                Button { model.toggle(.auto) } label: {
                    Label("Auto Enhance On", systemImage: "wand.and.sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.yellow)
                .foregroundStyle(.black)
            } else {
                Button { model.toggle(.auto) } label: {
                    Label("Auto Enhance", systemImage: "wand.and.sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.large)
        .disabled(model.isComputingAuto)
        if model.recipe.auto != nil {
            SliderRow(title: "Auto Strength", value: Binding(get: { model.recipe.autoIntensity },
                                                              set: { model.recipe.autoIntensity = $0 }),
                      range: 0...1, neutral: 1, isOn: !model.recipe.autoDisabled, alwaysSwitchable: true,
                      onToggle: { model.toggle(.auto) }, onEditingChanged: editing)
        }
        ForEach(EditAdjustment.Group.allCases) { group in
            VStack(alignment: .leading, spacing: 10) {
                Text(group.rawValue)
                    .font(.headline)
                ForEach(group.adjustments) { adjustment in
                    SliderRow(title: adjustment.title,
                              value: Binding(get: { model.recipe[adjustment] }, set: { model.recipe[adjustment] = $0 }),
                              range: adjustment.range, neutral: 0, isOn: model.recipe.isEnabled(adjustment),
                              onToggle: { model.toggle(.adjustment(adjustment)) }, onEditingChanged: editing)
                }
            }
            Divider()
        }
    }

    /// A slider drag is one Undo step.
    private func editing(_ started: Bool) {
        if started { model.beginChange() } else { model.endChange() }
    }

    @ViewBuilder
    private var filters: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 12)], spacing: 12) {
            ForEach(EditFilter.allCases) { filter in
                VStack(spacing: 6) {
                    FilterTile(filter: filter, image: model.filterThumbnails[filter],
                               isSelected: model.recipe.filter == filter, side: 110,
                               cornerRadius: 8, selection: .outlined)
                    Text(filter.title)
                        .font(.caption)
                        .foregroundStyle(model.recipe.filter == filter ? .primary : .secondary)
                }
                .onTapGesture { model.selectFilter(filter) }
            }
        }
        if model.recipe.filter != .original {
            SliderRow(title: "Intensity", value: $model.recipe.filterIntensity, range: 0...1, neutral: 1,
                      onEditingChanged: editing)
        }
    }

    @ViewBuilder
    private var crop: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Aspect").font(.headline)
            Picker("Aspect", selection: Binding(get: { model.recipe.cropAspect }, set: { model.setAspect($0) })) {
                ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            if model.recipe.cropAspect.hasOrientation {
                Picker("Orientation", selection: Binding(get: { model.recipe.cropPortrait },
                                                         set: { model.setAspect(model.recipe.cropAspect, portrait: $0) })) {
                    Label("Landscape", systemImage: "rectangle").tag(false)
                    Label("Portrait", systemImage: "rectangle.portrait").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        HStack {
            Button("Rotate", systemImage: "rotate.left") { model.rotateLeft() }
            Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flip() }
        }
        .buttonStyle(.bordered)
        SliderRow(title: "Straighten", value: $model.recipe.straighten, range: -45...45, neutral: 0, scale: 1, unit: "°",
                  onEditingChanged: editing)
        Button("Reset") { model.resetGeometry() }
            .disabled(!model.hasGeometryChanges)
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let neutral: Double
    var scale: Double = 100
    var unit = ""
    /// Switched on (Photos for Mac's checkmark); only adjustments set away from
    /// neutral can be switched off.
    var isOn = true
    /// Switchable at any value (Auto's strength), not only away from neutral.
    var alwaysSwitchable = false
    var onToggle: (() -> Void)?
    var onEditingChanged: (Bool) -> Void = { _ in }

    private var canToggle: Bool {
        onToggle != nil && (alwaysSwitchable || abs(value - neutral) > 0.0005 || !isOn)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let onToggle {
                    Button(action: onToggle) {
                        Image(systemName: isOn && canToggle ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isOn && canToggle ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canToggle)
                    .accessibilityLabel(!canToggle ? "\(title) Not Set" : isOn ? "Switch \(title) Off" : "Switch \(title) On")
                    .help(isOn ? "Switch off (the value is kept)" : "Switch on")
                }
                Text(title)
                    .foregroundStyle(isOn ? .primary : .secondary)
                Spacer()
                Text("\(Int((value * scale).rounded()))\(unit)")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .font(.callout)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { value = neutral }
            Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                .controlSize(.small)
                .accessibilityLabel(title)
                .disabled(!isOn)
                .opacity(isOn ? 1 : 0.4)
        }
        .help("Double-click the name to reset")
    }
}
#endif
