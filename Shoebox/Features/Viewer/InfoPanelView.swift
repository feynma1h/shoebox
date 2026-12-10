import SwiftUI

/// Metadata for the current item, as a grouped form: a summary of when it was taken, its
/// name and the camera, then one section per kind of detail.
///
/// The viewer shows it one of two ways (`Style`): under the media on an iPhone, which moves
/// up to make room, or in a card floating over the media on iPad and the Mac.
/// Text only. Location is shown as coordinates, never on a map or as a place name
/// (both would need the network). Nothing here can be edited.
struct InfoPanelView: View {
    enum Style {
        /// Under the media (iPhone). A downward drag on the panel, with its content scrolled
        /// to the top, moves the panel down and puts the info away.
        case stacked
        /// A card over the media (iPad, Mac), with a title and a close button. It is as tall
        /// as its content, up to `maxHeight`, and scrolls past that.
        case card(maxHeight: CGFloat)
    }

    let item: MediaItem
    var style = Style.card(maxHeight: .infinity)
    /// False while the stacked panel waits off screen: the details are not read until it
    /// comes in.
    var isActive = true

    @Environment(Library.self) private var library
    @Environment(ViewerModel.self) private var model
    @State private var details: MediaDetails?
    @State private var detailsID: MediaItem.ID?
    /// The card's form content height and its title row's, once laid out.
    @State private var contentHeight: CGFloat?
    @State private var headerHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .title2) private var cardCorner = Metrics.Viewer.Scaled.infoCardCorner

    private var sourceName: String? {
        library.sources.first { $0.id == item.sourceID }?.name
    }

    private var loaded: MediaDetails? { detailsID == item.id ? details : nil }

    var body: some View {
        switch style {
        case .stacked:
            form
                #if os(iOS)
                .background(Color(uiColor: .systemGroupedBackground))
                #endif
        case .card(let maxHeight):
            card(maxHeight: maxHeight)
        }
    }

    // MARK: Card

    private func card(maxHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Info")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(role: .close) {
                    withAnimation { model.showInfo = false }
                }
                .accessibilityLabel("Close Info")
            }
            .padding([.horizontal, .top])
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }

            form
                .scrollContentBackground(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                } action: { _, height in
                    // An empty report comes before the first layout; keeping it would hold
                    // the form at no height, where it never lays out its rows.
                    if height > 0 { contentHeight = height }
                }
                // As tall as its content until there is no more room; it scrolls past that.
                .frame(height: min(contentHeight ?? maxHeight, max(maxHeight - headerHeight, 0)))
        }
        // A frosted card that keeps the text readable over any photo; its corners follow
        // the window's, at the distance the card keeps from them.
        .background(.thickMaterial, in: cardShape)
    }

    private var cardShape: ConcentricRectangle {
        ConcentricRectangle(corners: .concentric(minimum: .fixed(cardCorner)), isUniform: true)
    }


    // MARK: Form

    private var form: some View {
        let _ = EditActivity.shared.revision // a video's length follows its trim
        let summary = ViewerFormat.infoSummary(item: item, details: loaded)
        return Form {
            Section {
                VStack(alignment: .leading) {
                    Text(summary.dateLine)
                        .font(.headline)
                    Text(summary.filename)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                #if os(iOS)
                .background {
                    if case .stacked = style { InfoPanelDragBridge(model: model) }
                }
                #endif

                LabeledContent(summary.camera ?? (item.kind == .video ? "Video" : "Photo")) {
                    Text(summary.badges.joined(separator: " · "))
                }
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading) {
                    if let lens = summary.lens { Text(lens) }
                    Text(summary.specs)
                }
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)

                if !summary.exposure.isEmpty {
                    exposure(summary.exposure)
                }
            }
            ForEach(ViewerFormat.infoSections(item: item, details: loaded, sourceName: sourceName)) { section in
                Section(section.title) {
                    ForEach(section.rows) { row in
                        LabeledContent(row.label) {
                            Text(row.value)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task(id: isActive ? item.id : nil) {
            if isActive { await loadDetails() }
        }
    }

    /// ISO, focal length, aperture, shutter… in one row, or one under another when the row
    /// does not fit (large text sizes, a narrow card).
    private func exposure(_ values: [String]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    if index > 0 { Divider() }
                    Text(value)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(maxWidth: .infinity)
                }
            }
            VStack(alignment: .leading) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                    Text(value)
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private func loadDetails() async {
        let result = await library.details(for: item)
        guard !Task.isCancelled else { return }
        details = result
        detailsID = item.id
    }
}

#if os(iOS)
import UIKit

/// Makes the stacked info panel behave like a system sheet: with its content scrolled to
/// the top, a downward drag stops scrolling and moves the panel (and the info progress)
/// with the finger instead. Scrolled down, the content scrolls first, and the drag takes
/// over once it reaches the top. Lives in the form's content and attaches a pan
/// recogniser to the form's scroll view.
private struct InfoPanelDragBridge: UIViewRepresentable {
    let model: ViewerModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onWindowChange = { [coordinator = context.coordinator] probe in coordinator.attach(near: probe) }
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {}

    static func dismantleUIView(_ view: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeView: UIView {
        var onWindowChange: (ProbeView) -> Void = { _ in }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange(self)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: ViewerModel
        private weak var scrollView: UIScrollView?
        private var pan: UIPanGestureRecognizer?
        /// The drag moves the panel rather than the content.
        private var isCapturing = false
        /// Finger position (window y) when the drag took over.
        private var baseline: CGFloat = 0
        private var lastY: CGFloat = 0
        private var lastMove = Date.distantPast

        init(model: ViewerModel) { self.model = model }

        func attach(near probe: UIView) {
            guard probe.window != nil, pan == nil else { return }
            var ancestor = probe.superview
            while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
            guard let scrollView = ancestor as? UIScrollView else {
                DebugHooks.trace("info panel: no scroll view found")
                return
            }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            scrollView.addGestureRecognizer(pan)
            self.scrollView = scrollView
            self.pan = pan
        }

        func detach() {
            if let pan { pan.view?.removeGestureRecognizer(pan) }
            pan = nil
            if isCapturing { endDrag(velocityY: 0, cancelled: true) }
            isCapturing = false
        }

        private var isAtTop: Bool {
            guard let scrollView else { return false }
            // Whole points: the offset settles a fraction of a point off.
            return (scrollView.contentOffset.y + scrollView.adjustedContentInset.top).rounded() <= 0
        }

        private func pinToTop() {
            guard let scrollView else { return }
            let top = CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top)
            if scrollView.contentOffset != top { scrollView.setContentOffset(top, animated: false) }
        }

        private func endDrag(velocityY: CGFloat, cancelled: Bool) {
            model.endInfoDrag(velocityY: velocityY, decelerationRate: UIScrollView.DecelerationRate.normal.rawValue,
                              cancelled: cancelled)
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, model.showInfo,
                  !model.dismissal.isActive else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.y) > abs(velocity.x)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            let y = pan.translation(in: pan.view?.window).y
            switch pan.state {
            case .began, .changed:
                if pan.state == .began { lastY = y }
                if y != lastY { lastMove = .now }
                if isCapturing {
                    pinToTop()
                    model.updateInfoDrag(translationY: y - baseline)
                } else if y > lastY, isAtTop {
                    // Heading down at the top: the panel takes the drag. Switching the
                    // scroll view's pan off and on cancels it for the rest of this touch.
                    isCapturing = true
                    baseline = y
                    if let scrollPan = scrollView?.panGestureRecognizer {
                        scrollPan.isEnabled = false
                        scrollPan.isEnabled = true
                    }
                    pinToTop()
                    model.beginInfoDrag()
                }
                lastY = y
            case .ended, .cancelled, .failed:
                if isCapturing {
                    let velocity = ViewerMath.releaseVelocity(reported: pan.velocity(in: pan.view?.window).y,
                                                              sinceLastMove: Date.now.timeIntervalSince(lastMove))
                    endDrag(velocityY: velocity, cancelled: pan.state != .ended)
                }
                isCapturing = false
            default:
                break
            }
        }
    }
}
#endif
