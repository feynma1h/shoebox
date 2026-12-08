import SwiftUI

/// The photo being edited, aspect-fitted. Press and hold shows the original
/// (outside Crop); in Crop the whole canvas shows with the crop box on top.
struct EditorCanvas: View {
    @Bindable var model: EditorModel

    var body: some View {
        GeometryReader { geometry in
            if let image = model.displayedImage {
                let size = CGSize(width: image.width, height: image.height)
                let fitted = Self.fittedRect(size, in: CGRect(origin: .zero, size: geometry.size))
                ZStack(alignment: .topLeading) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: fitted.width, height: fitted.height)
                        .position(x: fitted.midX, y: fitted.midY)
                        .accessibilityLabel(model.showsOriginal ? "Original photo" : "Edited photo")
                    if model.mode == .crop, model.previewIsCanvas, !model.showsOriginal {
                        CropOverlay(model: model, imageRect: fitted)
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

private struct HoldToCompare: ViewModifier {
    let model: EditorModel
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.onLongPressGesture(minimumDuration: 60, maximumDistance: 40) {
            } onPressingChanged: { pressing in
                model.showsOriginal = pressing
            }
        } else {
            content
        }
    }
}

/// Crop box with draggable corners and edges, the outside dimmed, thirds while dragging.
struct CropOverlay: View {
    @Bindable var model: EditorModel
    let imageRect: CGRect

    @State private var dragStart: EditCropRect?

    private var crop: EditCropRect { model.recipe.crop ?? .full }

    private var cropRect: CGRect {
        CGRect(x: imageRect.minX + crop.x * imageRect.width,
               y: imageRect.minY + crop.y * imageRect.height,
               width: crop.width * imageRect.width,
               height: crop.height * imageRect.height)
    }

    var body: some View {
        let rect = cropRect
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(imageRect.insetBy(dx: -1, dy: -1))
                path.addRect(rect)
            }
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

/// The thick L-shaped marks at the crop box's corners.
private nonisolated struct CornerMarks: Shape {
    let rect: CGRect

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
