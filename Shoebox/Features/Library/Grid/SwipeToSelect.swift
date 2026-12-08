import SwiftUI

/// The grid's content coordinate space: rows report their frames in it, and the
/// swipe-to-select gesture its location, so neither changes while scrolling.
enum GridSpace {
    static let content = "shoebox.grid.content"
}

/// Finds the item under a point of the grid's content, from the frames the
/// visible rows report (only while iOS select mode is on). Deliberately not
/// observable: rows reporting must not update any view.
final class GridHitTester {
    struct Row {
        var frame: CGRect
        /// Index of the row's first item in the grid's items.
        var start: Int
        var count: Int
        /// Width of a cell plus the spacing.
        var pitch: CGFloat
    }

    private var rows: [UUID: Row] = [:]
    /// Where the finger of a swipe to select is, in the grid's content.
    var dragPoint: CGPoint?

    func report(_ row: Row?, from reporter: UUID) {
        rows[reporter] = row
    }

    /// The index of the item at `point`, or nil when it is not over a row (a
    /// section header, the folder tiles). Points in the spacing between rows or
    /// past the last cell of a short row snap to the nearest cell.
    func index(at point: CGPoint) -> Int? {
        let slack = GridMetrics.spacing
        guard let row = rows.values.first(where: { $0.frame.minY - slack <= point.y && point.y < $0.frame.maxY }) else {
            return nil
        }
        let column = Int(((point.x - row.frame.minX) / max(row.pitch, 1)).rounded(.down))
        return row.start + min(max(column, 0), row.count - 1)
    }
}

extension View {
    /// Keeps `hitTester` told where this row is (iOS select mode).
    @ViewBuilder
    func gridRowHitTesting(_ hitTester: GridHitTester?, start: Int, count: Int, pitch: CGFloat) -> some View {
        #if os(iOS)
        if let hitTester {
            background(GridRowReporter(hitTester: hitTester, start: start, count: count, pitch: pitch))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct GridRowReporter: View {
    let hitTester: GridHitTester
    let start: Int
    let count: Int
    let pitch: CGFloat
    @State private var id = UUID()

    private struct Key: Equatable {
        var frame: CGRect
        var start: Int
        var count: Int
        var pitch: CGFloat
    }

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onChange(of: Key(frame: proxy.frame(in: .named(GridSpace.content)), start: start, count: count, pitch: pitch), initial: true) { _, key in
                    hitTester.report(GridHitTester.Row(frame: key.frame, start: key.start, count: key.count, pitch: key.pitch), from: id)
                }
                .onDisappear { hitTester.report(nil, from: id) }
        }
    }
}

/// Photos' swipe to select: in select mode, a drag that starts sideways over the
/// grid selects the cells it passes over (and can then go up and down); a drag
/// that starts vertically scrolls as usual. Reports locations in `GridSpace.content`.
struct SwipeToSelectGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    let onBegan: (CGPoint) -> Void
    let onChanged: (CGPoint) -> Void
    let onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let location = context.converter.location(in: .named(GridSpace.content))
        switch recognizer.state {
        case .began: onBegan(location)
        case .changed: onChanged(location)
        case .ended, .cancelled, .failed: onEnded()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Only a sideways start selects; anything else is left to the scroll view.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view)
            let dx = abs(translation.x) + abs(velocity.x) * 0.02
            let dy = abs(translation.y) + abs(velocity.y) * 0.02
            return dx > dy * 1.2
        }

        /// The scroll view waits for this gesture to decline before it scrolls, so a
        /// sideways swipe never moves the grid.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        /// Taps and the long-press menu keep working.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(other is UIPanGestureRecognizer)
        }
    }
}
#endif
