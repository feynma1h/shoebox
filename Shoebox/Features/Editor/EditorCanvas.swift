import SwiftUI

/// The photo being edited, aspect-fitted. Every mode shows the same uncropped canvas
/// image: outside Crop it is scaled and clipped so only the crop shows; in Crop the
/// whole canvas shows, with the crop box on top. Changing mode inside an animation is
/// therefore one continuous zoom, as in Photos. Press and hold shows the original
/// (outside Crop).
struct EditorCanvas: View {
    @Bindable var model: EditorModel
    /// Around the photo outside Crop, and in Crop (room for the crop handles).
    var insets = EdgeInsets()
    var cropInsets = EdgeInsets()

    private var isCropping: Bool { model.mode == .crop && !model.showsOriginal }

    var body: some View {
        GeometryReader { geometry in
            if let displayed = model.displayed {
                // In Crop the box follows the recipe as it is dragged; the image stays put.
                let layout = EditorCanvasLayout(
                    imageSize: CGSize(width: displayed.image.width, height: displayed.image.height),
                    crop: isCropping ? (model.recipe.crop ?? .full) : displayed.crop, showsWhole: isCropping,
                    in: CGRect(origin: .zero, size: geometry.size), insets: isCropping ? cropInsets : insets)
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
                                isActive: isCropping)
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
                Text("ORIGINAL")
                    .font(.caption.weight(.semibold))
                    .tracking(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.55), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(.top, 8)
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

/// Where the canvas image goes on screen, in the canvas view's coordinates.
struct EditorCanvasLayout: Equatable {
    /// The whole (uncropped) image.
    var imageRect: CGRect
    /// The crop on screen.
    var cropRect: CGRect
    /// What shows of the image: the crop, or in Crop the whole image.
    var visibleRect: CGRect

    /// `showsWhole` (Crop): the whole image fitted in `container` inset by `insets`.
    /// Otherwise the crop is fitted there and the image scaled and moved to match it.
    init(imageSize: CGSize, crop: EditCropRect, showsWhole: Bool, in container: CGRect, insets: EdgeInsets) {
        let area = CGRect(x: container.minX + insets.leading, y: container.minY + insets.top,
                          width: max(container.width - insets.leading - insets.trailing, 0),
                          height: max(container.height - insets.top - insets.bottom, 0))
        if showsWhole {
            imageRect = EditorCanvas.fittedRect(imageSize, in: area)
            cropRect = CGRect(x: imageRect.minX + crop.x * imageRect.width,
                              y: imageRect.minY + crop.y * imageRect.height,
                              width: crop.width * imageRect.width, height: crop.height * imageRect.height)
            visibleRect = imageRect
        } else {
            let cropped = CGSize(width: imageSize.width * crop.width, height: imageSize.height * crop.height)
            cropRect = EditorCanvas.fittedRect(cropped, in: area)
            let scale = cropped.width > 0 ? cropRect.width / cropped.width : 0
            imageRect = CGRect(x: cropRect.minX - crop.x * imageSize.width * scale,
                               y: cropRect.minY - crop.y * imageSize.height * scale,
                               width: imageSize.width * scale, height: imageSize.height * scale)
            visibleRect = cropRect
        }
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
            .gesture(LongPressGesture(minimumDuration: 60, maximumDistance: 40)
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
    /// In Crop: shown and draggable. Otherwise invisible, but laid out with the image so
    /// that it fades in and out in step with the zoom.
    let isActive: Bool

    @State private var dragStart: EditCropRect?

    private var crop: EditCropRect { model.recipe.crop ?? .full }

    var body: some View {
        let rect = cropRect
        ZStack(alignment: .topLeading) {
            CropDimming(outer: imageRect.insetBy(dx: -1, dy: -1), inner: rect)
                .fill(EditorStyle.background.opacity(0.7), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

            if dragStart != nil {
                Path { path in
                    for third in 1...2 {
                        let x = rect.minX + rect.width * CGFloat(third) / 3
                        let y = rect.minY + rect.height * CGFloat(third) / 3
                        path.move(to: CGPoint(x: x, y: rect.minY))
                        path.addLine(to: CGPoint(x: x, y: rect.maxY))
                        path.move(to: CGPoint(x: rect.minX, y: y))
                        path.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                }
                .stroke(.white.opacity(0.6), lineWidth: 0.5)
                .allowsHitTesting(false)
            }

            Rectangle()
                .stroke(.white.opacity(0.9), lineWidth: 1)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)

            CornerMarks(rect: rect)
                .stroke(.white, style: StrokeStyle(lineWidth: 3.5, lineCap: .square))
                .allowsHitTesting(false)

            if isActive {
                handles(rect)
            }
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
        let grab: CGFloat = 44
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
                    model.beginChange()
                }
                guard let start = dragStart, imageRect.width > 0, imageRect.height > 0 else { return }
                let translation = CGSize(width: value.translation.width / imageRect.width,
                                         height: value.translation.height / imageRect.height)
                model.recipe.crop = EditGeometry.drag(start, handle: handle, by: translation, unitRatio: model.cropUnitRatio)
            }
            .onEnded { _ in
                guard dragStart != nil else { return }
                dragStart = nil
                if model.recipe.crop?.isFull == true { model.recipe.crop = nil }
                model.endChange()
            }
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

/// The thick L-shaped marks at the crop box's corners.
private nonisolated struct CornerMarks: Shape {
    var rect: CGRect

    var animatableData: CGRect.AnimatableData {
        get { rect.animatableData }
        set { rect.animatableData = newValue }
    }

    func path(in _: CGRect) -> Path {
        let length = min(20, rect.width / 3, rect.height / 3)
        var path = Path()
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
        ]
        for (point, dx, dy) in corners {
            path.move(to: CGPoint(x: point.x + dx * length, y: point.y))
            path.addLine(to: point)
            path.addLine(to: CGPoint(x: point.x, y: point.y + dy * length))
        }
        return path
    }
}
