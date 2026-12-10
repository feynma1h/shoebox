import SwiftUI

#if os(iOS)
/// The editors' layout on a full-width iPad, as Photos has it there: the picture centred on
/// the screen, the mode rail at the leading edge, the tab's controls in a column at the
/// trailing edge and, in some tabs, a row along the bottom. Everything is placed against
/// the screen's edges (not the safe area), as Photos measures them.
struct EditorSideLayout<Picture: View, Rail: View, Controls: View, Bottom: View>: View {
    /// The Crop page (grey), as on iPhone: plain again while a crop handle is dragged.
    var cropping: Bool
    @ViewBuilder var picture: Picture
    @ViewBuilder var rail: Rail
    @ViewBuilder var controls: Controls
    @ViewBuilder var bottom: Bottom

    var body: some View {
        ZStack {
            picture
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            rail
                .padding(.leading, EditorLayout.sideRailInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .ignoresSafeArea()
            controls
                // Clear of the top bar, and centred on the screen.
                .padding(.vertical, 96)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .ignoresSafeArea()
            bottom
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
        }
        .background(EditorStyle.page(cropping: cropping).ignoresSafeArea())
        // Reset sits in the top bar's title slot here, as in Photos, not in the crop box.
        .environment(\.editorResetInTopBar, true)
    }
}

/// The bottom layout in an iPad window between Photos' iPhone and side layouts (about
/// 560–800 pt wide): the iPhone arrangement (picture, the tab's controls, the mode tabs),
/// but with the picture laid over the whole window so that expand can grow it to the
/// window's edges, under the bars, as Photos does.
struct EditorPadBottomLayout<Picture: View, Top: View, Controls: View>: View {
    /// The Crop page (grey), as on iPhone: plain again while a crop handle is dragged.
    var cropping: Bool
    var isExpanded: Bool
    /// The picture, given its insets outside Crop and in Crop (from the window's edges), and
    /// how far up from the window's bottom the controls reach (for what floats over the picture).
    @ViewBuilder var picture: (_ insets: EdgeInsets, _ cropInsets: EdgeInsets, _ controlsTop: CGFloat) -> Picture
    /// Above the picture (Crop's toolbar).
    @ViewBuilder var top: Top
    /// The tab's controls and the mode tabs, at the bottom.
    @ViewBuilder var controls: Controls

    @State private var safeArea = EdgeInsets()
    @State private var controlsHeight: CGFloat = 0

    var body: some View {
        let insets = EditorLayout.padBottomInsets(safeArea: safeArea, controlsHeight: controlsHeight, expanded: isExpanded)
        ZStack {
            picture(insets.normal, insets.crop, safeArea.bottom + controlsHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                // A spacer (not hit-testable), so the picture under it keeps its gestures.
                Spacer(minLength: 0)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) { top }
                controls
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
            }
        }
        .background(EditorStyle.page(cropping: cropping).ignoresSafeArea())
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeArea = $0 }
    }
}

// MARK: - Top bar

/// Crop's flip and rotate in the top bar's leading capsule (side layout).
struct EditorCropTopBarTools: View {
    let model: EditorModel

    var body: some View {
        Button("Flip", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") { model.flip() }
            .disabled(model.state != .ready)
        Button("Rotate", systemImage: "rotate.left") { withAnimation(.snappy) { model.rotateLeft() } }
            .disabled(model.state != .ready)
    }
}

/// The side layout's tool before ••• in the trailing capsule: expand (collapse once
/// expanded), or the aspect ratios in Crop. One item, so the capsule stays put.
struct EditorSideTrailingTool: View {
    let isCropping: Bool
    @Binding var showsAspects: Bool
    @Binding var isExpanded: Bool

    var body: some View {
        if isCropping {
            Button("Aspect Ratio", systemImage: showsAspects ? "aspectratio.fill" : "aspectratio") {
                withAnimation(.snappy) { showsAspects.toggle() }
            }
        } else {
            Button(isExpanded ? "Collapse" : "Expand",
                   systemImage: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                withAnimation(.snappy) { isExpanded.toggle() }
            }
        }
    }
}

/// ⌘Z / ⇧⌘Z where no Undo button shows.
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

enum EditorSideMetrics {
    /// The vertical ruler's height around the centre.
    static let rulerHeight: CGFloat = 360
    /// The tool column and the filter strip, at most (centred on the screen).
    static let columnHeight: CGFloat = 720
    /// Photos fades both out from about 330 pt from the screen's centre, gone by its ends.
    static let fadeOpaque: CGFloat = 320
    static let fadeClear: CGFloat = 360
}

// MARK: - Adjust

/// Adjust in the iPad side layout: a vertical column of round tool buttons (scrolls; the
/// one at the screen's centre is selected), its name in a pill before it, and the vertical
/// ruler at the screen's edge.
struct AdjustToolColumn: View {
    @Bindable var model: EditorModel
    @State private var scrolledID: String?

    static let buttonSize: CGFloat = 50
    private var tool: EditorTool { model.selectedTool }

    var body: some View {
        HStack(spacing: 11) {
            HStack(spacing: 28) {
                EditorNamePill(title: tool.title)
                column
            }
            EditorRuler(value: Binding(get: { model.value(of: tool) }, set: { model.setValue($0, for: tool) }),
                        range: tool.range, pointsPerUnit: 360, tickStep: 0.025, axis: .vertical,
                        isActive: !rulerIsDimmed,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                .frame(height: EditorSideMetrics.rulerHeight)
                .disabled(rulerIsDimmed)
        }
        .padding(.trailing, 28)
    }

    private var column: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                LazyVStack(spacing: 21) {
                    ForEach(EditorTool.all) { tool in
                        ToolButton(tool: tool, value: model.value(of: tool), isSelected: tool == self.tool,
                                   isOff: model.isOff(tool), isBusy: tool == .auto && model.isComputingAuto,
                                   diameter: Self.buttonSize)
                            .id(tool.id)
                            .onTapGesture { tap(tool) }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .contentMargins(.vertical, max(0, (geometry.size.height - Self.buttonSize) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $scrolledID, anchor: .center)
        }
        .frame(width: Self.buttonSize)
        .frame(maxHeight: EditorSideMetrics.columnHeight)
        .editorStripFade(axis: .vertical, opaque: EditorSideMetrics.fadeOpaque, clear: EditorSideMetrics.fadeClear)
        .onChange(of: scrolledID) { _, id in
            if let id, let tool = EditorTool.all.first(where: { $0.id == id }) { model.selectedTool = tool }
        }
        .onAppear { scrolledID = tool.id }
        .onChange(of: model.selectedTool) { _, tool in
            if scrolledID != tool.id { scrolledID = tool.id }
        }
    }

    /// Auto not applied yet, or the tool switched off: the ruler is greyed out.
    private var rulerIsDimmed: Bool {
        (tool == .auto && model.recipe.auto == nil) || model.isOff(tool)
    }

    /// As on iPhone: a tap on the selected button switches its tool off or back on; a tap
    /// on another one only selects it (Auto is also applied the first time).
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

// MARK: - Filters

/// Filters in the iPad side layout, as Photos has it: a vertical strip of touching tiles
/// (scrolls; the one at the screen's centre is picked, raised on its white rim), narrowing and
/// fading towards its ends, a dot beside Original, the filter's name in a pill before the
/// strip, and the vertical intensity ruler at the screen's edge once a filter is picked.
struct FilterColumn: View {
    @Bindable var model: EditorModel
    @State private var scrolledID: String?

    /// Photos on iPad: 54 pt tiles.
    static let tile: CGFloat = 54
    /// Room beside the tiles for the picked tile's rim and shadow and Original's dot.
    private static let overhang = FilterStrip.overhang
    /// Photos' column narrows about half as fast as its iPhone strip.
    private static let taperSpread: CGFloat = 2.5

    var body: some View {
        HStack(spacing: -4) {
            HStack(spacing: 36 - Self.overhang) {
                EditorNamePill(title: model.recipe.filter.title)
                strip
            }
            EditorRuler(value: $model.recipe.filterIntensity, range: 0...1, pointsPerUnit: 360, tickStep: 0.025,
                        neutral: 1, axis: .vertical,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                .frame(height: EditorSideMetrics.rulerHeight)
                .opacity(model.recipe.filter == .original ? 0 : 1)
                .disabled(model.recipe.filter == .original)
        }
        .padding(.trailing, 19)
    }

    private var strip: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(EditFilter.allCases) { filter in
                        FilterTile(filter: filter, image: model.filterThumbnails[filter],
                                   isSelected: model.recipe.filter == filter, side: Self.tile,
                                   stripEnd: filter == EditFilter.allCases.first ? .top
                                       : filter == EditFilter.allCases.last ? .bottom : nil,
                                   selection: .raised)
                            .editorOriginalDot(filter == .original, edge: .leading)
                            .editorStripTaper(axis: .vertical, pitch: Self.tile, spread: Self.taperSpread)
                            // The picked tile's rim lies over its neighbours' edges.
                            .zIndex(model.recipe.filter == filter ? 1 : 0)
                            .id(filter.id)
                            .onTapGesture {
                                withAnimation(.snappy) { scrolledID = filter.id }
                                model.selectFilter(filter)
                            }
                    }
                }
                .padding(.horizontal, Self.overhang)
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .contentMargins(.vertical, max(0, (geometry.size.height - Self.tile) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $scrolledID, anchor: .center)
            // Scrolling through the filters picks each one in turn: one Undo step per scroll.
            .onScrollPhaseChange { old, new in
                if old == .idle, new != .idle { model.beginChange() }
                if old != .idle, new == .idle { model.endChange() }
            }
        }
        .frame(width: Self.tile + 2 * Self.overhang)
        .frame(maxHeight: EditorSideMetrics.columnHeight)
        .editorStripFade(axis: .vertical, opaque: EditorSideMetrics.fadeOpaque, clear: EditorSideMetrics.fadeClear)
        .onChange(of: scrolledID) { _, id in
            if let id, let filter = EditFilter(rawValue: id), filter != model.recipe.filter { model.selectFilter(filter) }
        }
        .onAppear { scrolledID = model.recipe.filter.id }
        .onChange(of: model.recipe.filter) { _, filter in
            if scrolledID != filter.id { scrolledID = filter.id }
        }
    }
}

// MARK: - Crop

/// Crop in the iPad side layout: the straighten button at the screen's centre and the
/// vertical straighten ruler at its edge. As in Photos, the angle shows in the button,
/// ringed in yellow, once it is set. (Photos also has its two perspective buttons here.)
struct CropSideControls: View {
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    @Bindable var model: EditorModel

    private var angle: Int { Int(model.recipe.straighten.rounded()) }

    var body: some View {
        HStack(spacing: 15) {
            straightenButton
            EditorRuler(value: $model.recipe.straighten, range: -45...45, pointsPerUnit: 9, tickStep: 1,
                        axis: .vertical,
                        onEditingChanged: { $0 ? model.beginChange() : model.endChange() })
                .frame(height: EditorSideMetrics.rulerHeight)
        }
        .padding(.trailing, 19)
    }

    /// Photos' straighten button: selected (its tool is the ruler's); once set, the angle in
    /// yellow inside a yellow ring.
    private var straightenButton: some View {
        ZStack {
            Circle().fill(ink.opacity(0.06))
            Circle().stroke(angle != 0 ? Color.yellow : ink.opacity(0.45), lineWidth: angle != 0 ? 2 : 1.5)
            if angle != 0 {
                Text("\(angle)")
                    .font(.system(size: 15, weight: .medium).monospacedDigit())
                    .foregroundStyle(.yellow)
            } else {
                Image(systemName: "circle.and.line.horizontal.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(ink)
            }
        }
        .frame(width: 48, height: 48)
        .accessibilityElement()
        .accessibilityLabel("Straighten")
        .accessibilityValue(Text("\(angle)°"))
    }
}

/// The aspect ratios along the bottom in the iPad side layout: the orientation toggles,
/// then each ratio in capitals, the selected one in a grey capsule (as in Photos).
struct CropAspectRow: View {
    @Environment(\.colorScheme) private var colorScheme
    private var ink: Color { EditorStyle.ink(colorScheme) }
    @Bindable var model: EditorModel

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 10) {
                orientationButton(portrait: true)
                orientationButton(portrait: false)
            }
            // Greyed out but plainly there when the ratio has no orientation (as in Photos).
            .disabled(!model.recipe.cropAspect.hasOrientation)
            .padding(.trailing, 14)
            ForEach(CropAspect.allCases) { aspect in
                let selected = model.recipe.cropAspect == aspect
                Button(aspect.title.uppercased()) { withAnimation(.snappy) { model.setAspect(aspect) } }
                    .font(.body)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(selected ? ink.opacity(0.18) : Color.clear, in: Capsule())
                    .foregroundStyle(selected ? ink : ink.opacity(0.6))
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private func orientationButton(portrait: Bool) -> some View {
        let selected = model.recipe.cropAspect.hasOrientation && model.recipe.cropPortrait == portrait
        return Button {
            withAnimation(.snappy) { model.setAspect(model.recipe.cropAspect, portrait: portrait) }
        } label: {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(ink.opacity(selected ? 0.25 : 0.1))
                .strokeBorder(ink.opacity(selected ? 0.6 : 0.25), lineWidth: 1)
                .frame(width: portrait ? 19 : 28, height: portrait ? 28 : 19)
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(portrait ? "Portrait" : "Landscape")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
