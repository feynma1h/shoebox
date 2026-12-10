import SwiftUI

/// Photos-style thumbnail scrubber. Only the handful of cells that fit on screen
/// are ever built, positioned by hand around a fractional index, so the cost is
/// the same for 100 items or 100,000.
struct FilmstripView: View {
    let model: ViewerModel

    /// Fractional index currently centred in the strip.
    @State private var position: Double = 0
    @State private var dragStart: Double?

    #if os(iOS)
    /// Photos on iOS 27: 20 × 30 pt cells, 3 pt apart; the current one is square and
    /// stands 13 pt clear of its neighbours.
    static let cellSize = CGSize(width: 20, height: ViewerChromeLayout.filmstripHeight)
    static let currentWidth: CGFloat = 30
    private static let spacing: CGFloat = 3
    private static let currentGap: CGFloat = 15
    #else
    static let cellSize = CGSize(width: 30, height: 42)
    static let currentWidth: CGFloat = 30
    private static let spacing: CGFloat = 2
    private static let currentGap: CGFloat = 8
    #endif
    private var step: CGFloat { Self.cellSize.width + Self.spacing }

    var body: some View {
        GeometryReader { geometry in
            let radius = Int(geometry.size.width / 2 / step) + 2
            let window = ViewerMath.window(around: Int(position.rounded()), count: model.count, radius: radius)
            ZStack {
                ForEach(window, id: \.self) { index in
                    if let item = model.item(at: index) {
                        FilmstripCell(item: item, isCurrent: index == model.index && dragStart == nil)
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
        }
        .frame(height: Self.cellSize.height)
        #if os(iOS)
        // Photos fades the strip out towards both edges rather than cutting it off.
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: .black, location: 0.14),
                                   .init(color: .black, location: 0.86),
                                   .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        #endif
        .onAppear { position = Double(model.index) }
        .onChange(of: model.index) { _, new in
            guard dragStart == nil else { return }
            // Long jumps snap; short hops glide.
            if abs(Double(new) - position) > 12 {
                position = Double(new)
            } else {
                withAnimation(.snappy(duration: 0.25)) { position = Double(new) }
            }
        }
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

    /// The current cell gets breathing room on both sides, like Photos.
    private func offset(for index: Int) -> CGFloat {
        let distance = Double(index) - position
        let gap = Self.currentGap * CGFloat(min(max(distance, -1), 1))
        return CGFloat(distance) * step + (dragStart == nil ? gap : 0)
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let start = dragStart ?? position
                dragStart = start
                position = ViewerMath.filmstripPosition(start: start, translation: value.translation.width, step: step, count: model.count)
                model.show(index: Int(position.rounded()))
            }
            .onEnded { _ in
                dragStart = nil
                withAnimation(.snappy(duration: 0.2)) { position = Double(model.index) }
            }
    }
}

private struct FilmstripCell: View {
    let item: MediaItem
    let isCurrent: Bool

    @Environment(Library.self) private var library
    @Environment(ViewerModel.self) private var model
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Color.gray.opacity(0.25)
            if let image = image ?? model.filmstripThumbnail(for: item.id) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: isCurrent ? FilmstripView.currentWidth : FilmstripView.cellSize.width,
               height: FilmstripView.cellSize.height)
        .clipShape(RoundedRectangle(cornerRadius: isCurrent ? 4 : 2))
        .overlay(alignment: .bottomLeading) {
            if item.kind == .video {
                Image(systemName: "video.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(.white)
                    .shadow(radius: 1)
                    .padding(2)
            }
        }
        .contentShape(Rectangle())
        .task(id: item.id) {
            if let cached = model.filmstripThumbnail(for: item.id) {
                image = cached
                return
            }
            // Cells fly past while scrubbing; only load for ones that stay.
            try? await Task.sleep(for: .milliseconds(60))
            if Task.isCancelled { return }
            guard let thumbnail = await library.thumbnail(for: item, maxPixelSize: 128), !Task.isCancelled else { return }
            image = thumbnail
            model.cacheFilmstripThumbnail(thumbnail, for: item.id)
        }
    }
}
