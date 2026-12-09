import SwiftUI

/// Metadata for the current item, led by a summary card laid out like the one in Photos.
/// Beside the media on Mac and a landscape iPhone; under it on a portrait iPhone; in a
/// card floating over it on iPad.
/// Text only. Location is shown as coordinates, never on a map or as a place name
/// (both would need the network). Nothing here can be edited.
struct InfoPanelView: View {
    let item: MediaItem
    /// Stacked under the media (portrait iPhone): a downward drag on the panel, with its
    /// content scrolled to the top, moves the panel down and puts the info away.
    var isStacked = false
    /// False while the stacked panel waits off screen: the details are not read until
    /// it comes in.
    var isActive = true
    /// A card floating over the media (iPad), with a title and a close button.
    var isFloating = false
    /// The tallest the floating card may grow; its content scrolls past that.
    var maxHeight: CGFloat = .infinity

    @Environment(Library.self) private var library
    #if os(iOS)
    @Environment(ViewerModel.self) private var model
    #endif
    @State private var details: MediaDetails?
    @State private var detailsID: MediaItem.ID?
    /// Height of the floating card's content, once laid out.
    @State private var contentHeight: CGFloat?

    private var sourceName: String? {
        library.sources.first { $0.id == item.sourceID }?.name
    }

    var body: some View {
        #if os(iOS)
        cards
        #else
        form
        #endif
    }

    private var loaded: MediaDetails? { detailsID == item.id ? details : nil }

    private func loadDetails() async {
        let result = await library.details(for: item)
        guard !Task.isCancelled else { return }
        details = result
        detailsID = item.id
    }

    #if os(iOS)
    /// Photos' layout: the date and name as a heading, then grey cards on the grouped
    /// background. Shoebox's File section (drive, folder, kind) comes last.
    @ViewBuilder
    private var cards: some View {
        if isFloating {
            floatingCard
        } else {
            ScrollView {
                cardsContent
                    .background {
                        if isStacked { InfoPanelDragBridge(model: model) }
                    }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .task(id: isActive ? item.id : nil) {
                if isActive { await loadDetails() }
            }
        }
    }

    /// iPad: a glass card over the media, as in Photos. It carries its own "Info" title and
    /// close button, is as tall as its content up to `maxHeight`, and scrolls past that.
    private var floatingCard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text("Info")
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button {
                    withAnimation(.interpolatingSpring(ViewerModel.infoSpring)) { model.showInfo = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 20, weight: .regular))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Info")
            }
            .padding(.leading, Self.floatingTitleInset)
            .padding(.trailing, 5)
            .padding(.top, 9)
            .padding(.bottom, 14)

            ScrollView {
                cardsContent
                    .padding(.bottom, 16)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            // Unmeasured for the first frame only; the card then fits its content.
            .frame(height: min(contentHeight ?? 0, max(0, maxHeight - Self.floatingHeaderHeight)))
        }
        // Photos' card is heavily frosted, nearly white (nearly black in dark mode): over pure
        // green it reads about 88 % white, the photo underneath only a soft wash. Glass
        // blurs far less and lets too much through.
        // Drawn as its own layer: a material set as the background style would make the
        // secondary text vibrant, and too faint to read over a light photo.
        .background { Self.floatingShape.fill(.thickMaterial) }
        .shadow(color: .black.opacity(0.12), radius: 18, y: 4)
        .task(id: item.id) { await loadDetails() }
    }

    /// Measured on Photos (iPadOS 27): the title starts 17 pt in, centred 31 pt below the
    /// card's top edge; the header takes the top 67 pt.
    private static let floatingTitleInset: CGFloat = 17
    static let floatingHeaderHeight: CGFloat = 67
    private static let floatingShape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    private var cardsContent: some View {
        _ = EditActivity.shared.revision // a video's length follows its trim
        let summary = ViewerFormat.infoSummary(item: item, details: loaded)
        let sections = ViewerFormat.infoSections(item: item, details: loaded, sourceName: sourceName)
        return VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.dateLine)
                    .font(.headline)
                // The extension is in the badge on the card below.
                Text((summary.filename as NSString).deletingPathExtension)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)

            summaryCard(summary)

            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 6) {
                    Text(section.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                    VStack(spacing: 0) {
                        ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider().padding(.leading, 16) }
                            LabeledContent(row.label) {
                                Text(row.value)
                                    .multilineTextAlignment(.trailing)
                            }
                            .font(.callout)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        }
                    }
                    .background(Self.cardFill, in: Self.cardShape)
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private static let cardFill = Color(uiColor: .secondarySystemFill)
    private static let cardShape = RoundedRectangle(cornerRadius: 22, style: .continuous)

    private func summaryCard(_ summary: InfoSummary) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(summary.camera ?? (item.kind == .video ? "Video" : "Photo"))
                        .font(.callout.weight(.semibold))
                    Spacer(minLength: 8)
                    ForEach(summary.badges, id: \.self) { badge in
                        Text(badge)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .accessibilityElement(children: .combine)

                VStack(alignment: .leading, spacing: 3) {
                    if let lens = summary.lens { Text(lens) }
                    Text(summary.specs)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            .padding(16)

            if !summary.exposure.isEmpty {
                Divider()
                HStack(spacing: 0) {
                    ForEach(Array(summary.exposure.enumerated()), id: \.offset) { index, value in
                        if index > 0 { Divider() }
                        Text(value)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 34)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.cardFill, in: Self.cardShape)
    }
    #endif

    #if os(macOS)
    @ViewBuilder
    private var form: some View {
        let _ = EditActivity.shared.revision // a video's length follows its trim
        let summary = ViewerFormat.infoSummary(item: item, details: loaded)
        Form {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.dateLine)
                        .font(.callout.weight(.medium))
                    Text(summary.filename)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                .accessibilityElement(children: .combine)

                if summary.camera != nil || !summary.badges.isEmpty {
                    HStack(spacing: 6) {
                        Text(summary.camera ?? (item.kind == .video ? "Video" : "Photo"))
                            .font(.callout)
                        Spacer(minLength: 8)
                        ForEach(summary.badges, id: \.self) { badge in
                            Text(badge)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .accessibilityElement(children: .combine)
                }

                VStack(alignment: .leading, spacing: 3) {
                    if let lens = summary.lens { Text(lens) }
                    Text(summary.specs)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)

                if !summary.exposure.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(Array(summary.exposure.enumerated()), id: \.offset) { index, value in
                            if index > 0 { Divider() }
                            Text(value)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .accessibilityElement(children: .combine)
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
        .task(id: item.id) { await loadDetails() }
    }
    #endif
}


#if os(iOS)
import UIKit

/// Makes the stacked info panel behave like a system sheet: with its content scrolled to
/// the top, a downward drag stops scrolling and moves the panel (and the info progress)
/// with the finger instead. Scrolled down, the content scrolls first, and the drag takes
/// over once it reaches the top. Lives in the scroll content and attaches a pan
/// recogniser to the enclosing UIScrollView.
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
            if isCapturing { model.endInfoDrag(velocityY: 0, cancelled: true) }
            isCapturing = false
        }

        private var isAtTop: Bool {
            guard let scrollView else { return false }
            return scrollView.contentOffset.y <= -scrollView.adjustedContentInset.top + 0.5
        }

        private func pinToTop() {
            guard let scrollView else { return }
            let top = CGPoint(x: scrollView.contentOffset.x, y: -scrollView.adjustedContentInset.top)
            if scrollView.contentOffset != top { scrollView.setContentOffset(top, animated: false) }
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
                    DebugHooks.trace("info panel drag travel=\(y - baseline) progress=\(model.infoProgress)")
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
                    DebugHooks.trace("info panel drag takes over")
                }
                lastY = y
            case .ended, .cancelled, .failed:
                if isCapturing {
                    let velocity = ViewerMath.releaseVelocity(reported: pan.velocity(in: pan.view?.window).y,
                                                              sinceLastMove: Date.now.timeIntervalSince(lastMove))
                    DebugHooks.trace("info panel drag ends travel=\(y - baseline) velocity=\(velocity)")
                    model.endInfoDrag(velocityY: velocity, cancelled: pan.state != .ended)
                }
                isCapturing = false
            default:
                break
            }
        }
    }
}
#endif
