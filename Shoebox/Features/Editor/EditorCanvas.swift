import SwiftUI

/// The photo being edited, aspect-fitted. Every mode shows the same uncropped canvas
/// image, scaled and clipped so only the crop shows; in Crop the crop is fitted to a
/// smaller area with the crop box around it, and while a handle is dragged the rest of
/// the image shows too. Changing mode inside an animation is therefore one continuous
/// zoom, as in Photos. Press and hold shows the original (outside Crop).
struct EditorCanvas: View {
    @Bindable var model: EditorModel
    /// Around the photo outside Crop, and in Crop (room for the crop handles).
    var insets = EdgeInsets()
    var cropInsets = EdgeInsets()

    private var isCropping: Bool { model.mode == .crop && !model.showsOriginal }

    var body: some View {
        GeometryReader { geometry in
            if let displayed = model.displayed {
                // In Crop the box follows the recipe as it is dragged; the image stays put,
                // fitted to the crop the drag began with, until the canvas settles.
                let anchor = isCropping ? model.cropAnchor : nil
                let imageSize = CGSize(width: displayed.image.width, height: displayed.image.height)
                let canvas = CGRect(origin: .zero, size: geometry.size)
                let layout = EditorCanvasLayout(
                    imageSize: imageSize,
                    crop: isCropping ? (model.recipe.crop ?? .full) : displayed.crop, fitting: anchor,
                    revealsWhole: anchor != nil,
                    in: canvas, insets: isCropping ? cropInsets : insets)
                // Opened from the Mac viewer: the photo fitted in the viewer's page, exactly where
                // the viewer draws it, worked out afresh in every frame so it stays put in the
                // window while the canvas itself moves (the library's sidebar going).
                let handoff = model.handoffFrame.map { page in
                    let global = geometry.frame(in: .global)
                    return EditorCanvasLayout(imageSize: imageSize, crop: displayed.crop,
                                              in: page.offsetBy(dx: -global.minX, dy: -global.minY), insets: EdgeInsets())
                }
                EditorHandoffBlend(progress: model.isAtHandoff ? 1 : 0, layout: layout, handoff: handoff,
                                   canvas: canvas) { layout, clip in
                    ZStack(alignment: .topLeading) {
                        Image(decorative: displayed.image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: layout.imageRect.width, height: layout.imageRect.height)
                            .position(x: layout.imageRect.midX, y: layout.imageRect.midY)
                            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                            .mask(alignment: .topLeading) {
                                Rectangle()
                                    .frame(width: layout.visibleRect.width, height: layout.visibleRect.height)
                                    .offset(x: layout.visibleRect.minX, y: layout.visibleRect.minY)
                            }
                            .accessibilityLabel(model.showsOriginal ? "Original photo" : "Edited photo")
                        // Always there, so it moves with the image and only fades in and out.
                        CropOverlay(model: model, imageRect: layout.imageRect, cropRect: layout.cropRect,
                                    area: layout.area, isActive: isCropping)
                    }
                    // While a handle is dragged the zoomed image reaches past the canvas, and at
                    // the viewer's place the photo may too.
                    .mask(alignment: .topLeading) {
                        Rectangle()
                            .frame(width: clip.width, height: clip.height)
                            .offset(x: clip.minX, y: clip.minY)
                    }
                }
            } else if model.state == .loading {
                ProgressView()
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .contentShape(Rectangle())
        .modifier(HoldToCompare(model: model, isEnabled: model.mode != .crop))
        .overlay(alignment: .top) {
            if model.showsOriginal {
                EditorNamePill(title: String(localized: "Original"), fill: .frosted)
                    .padding(.top)
                    .allowsHitTesting(false)
            }
        }
    }

    static func fittedRect(_ content: CGSize, in container: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: container.midX - size.width / 2, y: container.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}

/// The canvas between the viewer's place for the photo (`progress` 1) and its own (0). It
/// is animatable, so in every frame of the move both ends are worked out from where the canvas
/// is then, and the photo leaves the viewer's place without a jump even as the canvas moves.
private struct EditorHandoffBlend<Content: View>: View, Animatable {
    var progress: Double
    let layout: EditorCanvasLayout
    let handoff: EditorCanvasLayout?
    let canvas: CGRect
    @ViewBuilder let content: (EditorCanvasLayout, CGRect) -> Content

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        if let handoff, progress > 0 {
            content(layout.blended(toward: handoff, by: progress),
                    EditorCanvasLayout.mix(canvas, canvas.union(handoff.imageRect), progress))
        } else {
            content(layout, canvas)
        }
    }
}

/// Where the canvas image goes on screen, in the canvas view's coordinates.
struct EditorCanvasLayout: Equatable {
    /// The whole (uncropped) image.
    var imageRect: CGRect
    /// The crop on screen.
    var cropRect: CGRect
    /// What shows of the image: the crop, or the whole image while a crop handle is dragged.
    var visibleRect: CGRect
    /// `container` inset by `insets`: the room the crop is fitted to.
    var area: CGRect

    /// The `fitting` crop (by default `crop`) is fitted to `container` inset by `insets`,
    /// the image scaled and moved to match it, and `crop` placed on that image.
    /// `revealsWhole` shows all of the image instead of only the crop.
    init(imageSize: CGSize, crop: EditCropRect, fitting: EditCropRect? = nil, revealsWhole: Bool = false,
         in container: CGRect, insets: EdgeInsets) {
        area = CGRect(x: container.minX + insets.leading, y: container.minY + insets.top,
                      width: max(container.width - insets.leading - insets.trailing, 0),
                      height: max(container.height - insets.top - insets.bottom, 0))
        let fit = fitting ?? crop
        let fitted = CGSize(width: imageSize.width * fit.width, height: imageSize.height * fit.height)
        let fitRect = EditorCanvas.fittedRect(fitted, in: area)
        let scale = fitted.width > 0 ? fitRect.width / fitted.width : 0
        imageRect = CGRect(x: fitRect.minX - fit.x * imageSize.width * scale,
                           y: fitRect.minY - fit.y * imageSize.height * scale,
                           width: imageSize.width * scale, height: imageSize.height * scale)
        cropRect = fitting == nil ? fitRect
            : CGRect(x: imageRect.minX + crop.x * imageRect.width, y: imageRect.minY + crop.y * imageRect.height,
                     width: crop.width * imageRect.width, height: crop.height * imageRect.height)
        visibleRect = revealsWhole ? imageRect : cropRect
    }

    /// `self` moved `t` of the way (0…1) to `other`.
    func blended(toward other: Self, by t: Double) -> Self {
        var result = self
        result.imageRect = Self.mix(imageRect, other.imageRect, t)
        result.cropRect = Self.mix(cropRect, other.cropRect, t)
        result.visibleRect = Self.mix(visibleRect, other.visibleRect, t)
        result.area = Self.mix(area, other.area, t)
        return result
    }

    /// `a` moved `t` of the way to `b`.
    static func mix(_ a: CGRect, _ b: CGRect, _ t: Double) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t, y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t, height: a.height + (b.height - a.height) * t)
    }

    /// The part of the image (in unit coordinates) that is inside `area`: how far a crop
    /// handle may be dragged while the image holds still.
    static func unitBounds(of imageRect: CGRect, in area: CGRect) -> EditCropRect {
        guard imageRect.width > 0, imageRect.height > 0 else { return .full }
        let x0 = max((area.minX - imageRect.minX) / imageRect.width, 0)
        let y0 = max((area.minY - imageRect.minY) / imageRect.height, 0)
        let x1 = min((area.maxX - imageRect.minX) / imageRect.width, 1)
        let y1 = min((area.maxY - imageRect.minY) / imageRect.height, 1)
        return EditCropRect(x: x0, y: y0, width: max(x1 - x0, 0), height: max(y1 - y0, 0))
    }
}

/// Press and hold shows the original. The gesture is always attached and only switched
/// off (in Crop), so the canvas keeps its identity and changing mode animates.
private struct HoldToCompare: ViewModifier {
    let model: EditorModel
    let isEnabled: Bool

    @GestureState private var isPressing = false

    func body(content: Content) -> some View {
        content
            // A press that never completes: it only reports that the finger is down.
            .gesture(LongPressGesture(minimumDuration: .infinity)
                .updating($isPressing) { pressing, state, _ in state = pressing },
                     isEnabled: isEnabled)
            .onChange(of: isPressing) { _, pressing in model.showsOriginal = pressing }
    }
}

/// Crop box with draggable corners and edges, the outside dimmed, thirds while dragging.
struct CropOverlay: View {
    @Bindable var model: EditorModel
    let imageRect: CGRect
    let cropRect: CGRect
    /// The room the crop is fitted to: the box is kept inside it while dragged.
    let area: CGRect
    /// In Crop: shown and draggable. Otherwise invisible, but laid out with the image so
    /// that it fades in and out in step with the zoom.
    let isActive: Bool

    @State private var dragStart: EditCropRect?
    /// Zooms the canvas to fit the new crop a moment after a drag ends.
    @State private var settle: Task<Void, Never>?
    @ScaledMetric(relativeTo: .body) private var mark = Metrics.Editor.Scaled.mark

    private var crop: EditCropRect { model.recipe.crop ?? .full }
    private static let grab = Metrics.Editor.Gesture.handleGrab

    var body: some View {
        let rect = cropRect
        ZStack(alignment: .topLeading) {
            CropDimming(outer: imageRect.insetBy(dx: -1, dy: -1), inner: rect)
                .fill(EditorStyle.cropDimming(dragging: model.isDraggingCrop), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

            if dragStart != nil {
                Path { path in
                    let divisions = Metrics.Editor.Math.cropGridDivisions
                    for line in 1..<divisions {
                        let x = rect.minX + rect.width * CGFloat(line) / CGFloat(divisions)
                        let y = rect.minY + rect.height * CGFloat(line) / CGFloat(divisions)
                        path.move(to: CGPoint(x: x, y: rect.minY))
                        path.addLine(to: CGPoint(x: x, y: rect.maxY))
                        path.move(to: CGPoint(x: rect.minX, y: y))
                        path.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                }
                .stroke(.white.secondary, lineWidth: 0.5)
                .allowsHitTesting(false)
            }

            // The outline and marks in the text colour, as Photos draws them on its grey
            // Crop page (black in light mode, white in dark). The marks are half a handle's
            // grab long, so they show where to take hold.
            Rectangle()
                .stroke(.primary, lineWidth: 1)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)

            CropMarks(rect: rect, thickness: mark, length: Self.grab / 2)
                .fill(.primary)
                .allowsHitTesting(false)

            if isActive {
                handles(rect)
            }

            #if os(iOS)
            // Reset at the top of the crop area, centred, as in Photos: the same place for every
            // photo and crop (over a box that reaches the top). The Mac has it in the sidebar.
            if isActive, model.hasGeometryChanges, !model.isDraggingCrop {
                Color.clear
                    .frame(width: area.width, height: area.height)
                    .overlay(alignment: .top) {
                        EditorResetPill { withAnimation(.snappy) { model.resetGeometry() } }
                            .fixedSize()
                    }
                    .offset(x: area.minX, y: area.minY)
                    .transition(.opacity)
            }
            #endif
        }
        .opacity(isActive ? 1 : 0)
        .accessibilityHidden(!isActive)
    }

    private func handles(_ rect: CGRect) -> some View {
        ForEach(Self.handleOrder, id: \.self) { handle in
            let zone = hitZone(for: handle, in: rect)
            Color.clear
                .contentShape(Rectangle())
                .frame(width: max(zone.width, 1), height: max(zone.height, 1))
                .position(x: zone.midX, y: zone.midY)
                .gesture(drag(handle))
                .accessibilityHidden(true)
        }
    }

    /// Later entries sit on top: corners win over edges, edges over the middle.
    private static let handleOrder: [EditGeometry.Handle] = [
        .move, .top, .bottom, .leading, .trailing, .topLeading, .topTrailing, .bottomLeading, .bottomTrailing,
    ]

    private func hitZone(for handle: EditGeometry.Handle, in rect: CGRect) -> CGRect {
        let grab = Self.grab
        let half = grab / 2
        switch handle {
        case .move: return rect.insetBy(dx: half, dy: half)
        case .topLeading: return CGRect(x: rect.minX - half, y: rect.minY - half, width: grab, height: grab)
        case .topTrailing: return CGRect(x: rect.maxX - half, y: rect.minY - half, width: grab, height: grab)
        case .bottomLeading: return CGRect(x: rect.minX - half, y: rect.maxY - half, width: grab, height: grab)
        case .bottomTrailing: return CGRect(x: rect.maxX - half, y: rect.maxY - half, width: grab, height: grab)
        case .top: return CGRect(x: rect.minX + half, y: rect.minY - half, width: max(rect.width - grab, 0), height: grab)
        case .bottom: return CGRect(x: rect.minX + half, y: rect.maxY - half, width: max(rect.width - grab, 0), height: grab)
        case .leading: return CGRect(x: rect.minX - half, y: rect.minY + half, width: grab, height: max(rect.height - grab, 0))
        case .trailing: return CGRect(x: rect.maxX - half, y: rect.minY + half, width: grab, height: max(rect.height - grab, 0))
        }
    }

    private func drag(_ handle: EditGeometry.Handle) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if dragStart == nil {
                    dragStart = crop
                    settle?.cancel()
                    if model.cropAnchor == nil { model.cropAnchor = crop }
                    model.beginChange()
                    withAnimation(.snappy) { model.isDraggingCrop = true }
                }
                guard let start = dragStart, imageRect.width > 0, imageRect.height > 0 else { return }
                let translation = CGSize(width: value.translation.width / imageRect.width,
                                         height: value.translation.height / imageRect.height)
                let bounds = unitBounds
                let dragged = EditGeometry.drag(start, handle: handle, by: Self.clamp(translation, of: start,
                                                handle: handle, to: bounds), unitRatio: model.cropUnitRatio)
                // The image holds still, so the box stays in the room it has (with an aspect
                // ratio a corner can still push the other side out: then it stops).
                guard bounds.contains(dragged) else { return }
                model.recipe.crop = dragged
            }
            .onEnded { _ in
                guard dragStart != nil else { return }
                dragStart = nil
                withAnimation(.snappy) { model.isDraggingCrop = false }
                if model.recipe.crop?.isFull == true { model.recipe.crop = nil }
                model.endChange()
                // As in Photos: a moment later the canvas zooms to fit the new crop.
                settle = Task {
                    try? await Task.sleep(for: Metrics.Editor.Gesture.cropSettleDelay)
                    guard !Task.isCancelled else { return }
                    withAnimation(.smooth) { model.cropAnchor = nil }
                }
            }
    }

    /// The part of the image inside the crop area, in unit coordinates.
    private var unitBounds: EditCropRect { EditorCanvasLayout.unitBounds(of: imageRect, in: area) }

    /// Limits a drag so the edges it moves stay inside `bounds`.
    static func clamp(_ translation: CGSize, of start: EditCropRect, handle: EditGeometry.Handle,
                      to bounds: EditCropRect) -> CGSize {
        var dx = translation.width, dy = translation.height
        if handle == .move {
            dx = min(max(dx, bounds.minX - start.minX), bounds.maxX - start.maxX)
            dy = min(max(dy, bounds.minY - start.minY), bounds.maxY - start.maxY)
            return CGSize(width: dx, height: dy)
        }
        if handle.movesLeft { dx = max(dx, bounds.minX - start.minX) }
        if handle.movesRight { dx = min(dx, bounds.maxX - start.maxX) }
        if handle.movesTop { dy = max(dy, bounds.minY - start.minY) }
        if handle.movesBottom { dy = min(dy, bounds.maxY - start.maxY) }
        return CGSize(width: dx, height: dy)
    }
}

/// Everything of the image outside the crop box (even-odd filled), animatable so it
/// moves with the image.
private nonisolated struct CropDimming: Shape {
    var outer: CGRect
    var inner: CGRect

    var animatableData: AnimatablePair<CGRect.AnimatableData, CGRect.AnimatableData> {
        get { AnimatablePair(outer.animatableData, inner.animatableData) }
        set { outer.animatableData = newValue.first; inner.animatableData = newValue.second }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        path.addRect(outer)
        path.addRect(inner)
        return path
    }
}

/// The thick marks around the crop box: an L at each corner and a short bar at the middle
/// of each side, `length` long and `thickness` thick. They sit just outside the box (their
/// outer edges flush with it), so they never cover the picture. Animatable so they move with
/// the zoom into Crop.
nonisolated struct CropMarks: Shape {
    var rect: CGRect
    var thickness: CGFloat
    var length: CGFloat

    var animatableData: CGRect.AnimatableData {
        get { rect.animatableData }
        set { rect.animatableData = newValue }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        guard rect.width > 0, rect.height > 0 else { return path }
        let t = thickness
        let arm = length
        // Corners: each arm runs from the outer corner along the side, outside the box.
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
        ]
        for (point, dx, dy) in corners {
            let outer = CGPoint(x: point.x - dx * t, y: point.y - dy * t)
            // `arm` long in all, counted from the outer corner.
            let divisions = CGFloat(Metrics.Editor.Math.cropGridDivisions)
            let horizontalArm = min(arm - t, rect.width / divisions)
            let verticalArm = min(arm - t, rect.height / divisions)
            // Along the top or bottom.
            path.addRect(Self.rect(from: outer, to: CGPoint(x: point.x + dx * horizontalArm, y: point.y)))
            // Along the left or right side.
            path.addRect(Self.rect(from: outer, to: CGPoint(x: point.x, y: point.y + dy * verticalArm)))
        }
        // Middle of each side, if there is room between the corner arms.
        let horizontal = min(length, max(rect.width - 2 * arm, 0))
        if horizontal > 0 {
            path.addRect(CGRect(x: rect.midX - horizontal / 2, y: rect.minY - t, width: horizontal, height: t))
            path.addRect(CGRect(x: rect.midX - horizontal / 2, y: rect.maxY, width: horizontal, height: t))
        }
        let vertical = min(length, max(rect.height - 2 * arm, 0))
        if vertical > 0 {
            path.addRect(CGRect(x: rect.minX - t, y: rect.midY - vertical / 2, width: t, height: vertical))
            path.addRect(CGRect(x: rect.maxX, y: rect.midY - vertical / 2, width: t, height: vertical))
        }
        return path
    }

    private static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }
}

extension EditCropRect {
    /// Whether `other` lies inside this rectangle (allowing for rounding).
    func contains(_ other: EditCropRect) -> Bool {
        // Half the digits of a Double: well above rounding, well below anything visible.
        let slack = Double.ulpOfOne.squareRoot()
        return other.minX >= minX - slack && other.minY >= minY - slack
            && other.maxX <= maxX + slack && other.maxY <= maxY + slack
    }
}
