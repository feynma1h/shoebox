import SwiftUI

#if os(iOS)
// iPhone and iPad only: the Mac viewer has no filmstrip (arrow keys, trackpad swipes and
// the edge buttons page there).
/// Photos-style thumbnail scrubber. Only the handful of cells that fit on screen
/// are ever built, positioned by hand around a fractional index, so the cost is
/// the same for 100 items or 100,000.
struct FilmstripView: View {
    let model: ViewerModel

    /// Fractional index currently centred in the strip.
    @State private var position: Double = 0
    @State private var dragStart: Double?

    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var cellWidth = Metrics.Viewer.Scaled.filmstripCellWidth
    @ScaledMetric(relativeTo: .body) private var cellHeight = Metrics.Viewer.Scaled.filmstripCellHeight
    @ScaledMetric(relativeTo: .body) private var spacing = Metrics.Viewer.Scaled.filmstripSpacing
    @ScaledMetric(relativeTo: .body) private var currentGap = Metrics.Viewer.Scaled.filmstripCurrentGap
    @ScaledMetric(relativeTo: .body) private var cornerRadius = Metrics.Viewer.Scaled.filmstripCornerRadius

    /// A thin portrait cell per item; the current one is as wide as it is tall and stands
    /// a little apart from its neighbours.
    private var cellSize: CGSize { CGSize(width: cellWidth, height: cellHeight) }
    private var currentWidth: CGFloat { cellHeight }
    private var step: CGFloat { cellWidth + spacing }
    /// The strip fades out over this much at each end rather than being cut off.
    private var fadeLength: CGFloat { currentWidth + currentGap }
    /// Thumbnails are loaded at the size a cell is drawn at.
    private var thumbnailPixels: Int { Int((max(currentWidth, cellHeight) * displayScale).rounded(.up)) }

    var body: some View {
        GeometryReader { geometry in
            let window = ViewerMath.window(around: Int(position.rounded()), count: model.count,
                                           radius: visibleRadius(width: geometry.size.width))
            ZStack {
                ForEach(window, id: \.self) { index in
                    if let item = model.item(at: index) {
                        FilmstripCell(item: item, isCurrent: index == model.index && dragStart == nil,
                                      size: cellSize, currentWidth: currentWidth, cornerRadius: cornerRadius,
                                      thumbnailPixels: thumbnailPixels)
                            .offset(x: offset(for: index))
                            .onTapGesture { model.show(index: index) }
                            .id(item.id)
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .clipped()
            .gesture(scrub)
            .mask { edgeFade(width: geometry.size.width) }
            .onChange(of: model.index) { _, new in
                guard dragStart == nil else { return }
                // A jump past the cells on screen snaps; a short hop glides.
                if abs(Double(new) - position) > Double(visibleRadius(width: geometry.size.width)) {
                    position = Double(new)
                } else {
                    withAnimation(.snappy) { position = Double(new) }
                }
            }
        }
        .frame(height: cellSize.height)
        .onAppear { position = Double(model.index) }
        .accessibilityElement()
        .accessibilityLabel("Filmstrip")
        .accessibilityValue(ViewerFormat.position(index: model.index, count: model.count))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: model.step(by: 1)
            case .decrement: model.step(by: -1)
            @unknown default: break
            }
        }
    }

    /// How many cells fit either side of the centre, plus room for the ones entering view.
    private func visibleRadius(width: CGFloat) -> Int {
        Int(width / 2 / step) + 2
    }

    /// Clear at both ends, opaque in between: the strip fades out towards the edges rather
    /// than being cut off.
    private func edgeFade(width: CGFloat) -> some View {
        let fade = width > 0 ? min(fadeLength / width, 0.5) : 0
        return LinearGradient(stops: [.init(color: .clear, location: 0),
                                      .init(color: .black, location: fade),
                                      .init(color: .black, location: 1 - fade),
                                      .init(color: .clear, location: 1)],
                              startPoint: .leading, endPoint: .trailing)
    }

    /// The current cell gets breathing room on both sides, like Photos.
    private func offset(for index: Int) -> CGFloat {
        let distance = Double(index) - position
        let gap = currentGap * CGFloat(min(max(distance, -1), 1))
        return CGFloat(distance) * step + (dragStart == nil ? gap : 0)
    }

    private var scrub: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = dragStart ?? position
                dragStart = start
                position = ViewerMath.filmstripPosition(start: start, translation: value.translation.width, step: step, count: model.count)
                model.show(index: Int(position.rounded()))
            }
            .onEnded { _ in
                dragStart = nil
                withAnimation(.snappy) { position = Double(model.index) }
            }
    }
}

private struct FilmstripCell: View {
    let item: MediaItem
    let isCurrent: Bool
    let size: CGSize
    let currentWidth: CGFloat
    let cornerRadius: CGFloat
    let thumbnailPixels: Int

    @Environment(Library.self) private var library
    @Environment(ViewerModel.self) private var model
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image = image ?? model.filmstripThumbnail(for: item.id) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: isCurrent ? currentWidth : size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: isCurrent ? cornerRadius * 2 : cornerRadius))
        .overlay(alignment: .bottomLeading) {
            if item.kind == .video {
                Image(systemName: "video.fill")
                    .font(.caption2)
                    .imageScale(.small)
                    .foregroundStyle(.white)
                    .shadow(radius: 1)
            }
        }
        .contentShape(Rectangle())
        .task(id: item.id) {
            if let cached = model.filmstripThumbnail(for: item.id) {
                image = cached
                return
            }
            // Cells fly past while scrubbing; only load for ones that stay.
            try? await Task.sleep(for: Metrics.Viewer.Timing.filmstripLoadDelay)
            if Task.isCancelled { return }
            guard let thumbnail = await library.thumbnail(for: item, maxPixelSize: thumbnailPixels),
                  !Task.isCancelled else { return }
            image = thumbnail
            model.cacheFilmstripThumbnail(thumbnail, for: item.id)
        }
    }
}
#endif
