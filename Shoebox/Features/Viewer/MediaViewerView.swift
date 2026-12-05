import SwiftUI

/// Full-window, one-up viewer for one item out of an ordered list.
///
/// The initializer is the contract with the library UI and must stay as is:
/// - `items`: the ordered list being browsed (same order as the grid).
/// - `currentID`: the item shown; the viewer updates it as the user pages, so
///   the grid can scroll to it on close.
/// - `onClose`: ask the presenter to dismiss.
/// `Library` is read from the environment.
///
/// Strictly read-only and offline: there are no delete / edit / share / export
/// actions, and video never leaves the device (see `VideoPlayback`).
struct MediaViewerView: View {
    let items: [MediaItem]
    @Binding var currentID: MediaItem.ID
    var onClose: () -> Void

    @Environment(Library.self) private var library
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var model = ViewerModel()
    #if os(iOS)
    @Environment(\.viewerDismissDestination) private var dismissDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The pager's frame in window coordinates.
    @State private var stageFrame: CGRect = .zero
    #endif

    init(items: [MediaItem], currentID: Binding<MediaItem.ID>, onClose: @escaping () -> Void) {
        self.items = items
        self._currentID = currentID
        self.onClose = onClose
    }

    /// Cheap stand-in for comparing two (possibly 100,000-element) item arrays on every update.
    private struct ItemsSignature: Equatable {
        var count: Int
        var first: MediaItem.ID?
        var last: MediaItem.ID?
        var revision: Int
    }

    private var itemsSignature: ItemsSignature {
        ItemsSignature(count: items.count, first: items.first?.id, last: items.last?.id, revision: library.revision)
    }

    /// Where the info goes, as in Photos: beside the media on Mac, iPad and a landscape
    /// iPhone; under it on a portrait iPhone.
    private var usesSidePanel: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular || verticalSizeClass == .compact
        #endif
    }

    private var sidePanelWidth: CGFloat {
        #if os(iOS)
        if horizontalSizeClass != .regular { return 340 }
        #endif
        return 320
    }

    /// Info stacked under the media (portrait iPhone).
    private var inlineInfoShown: Bool { model.showInfo && !usesSidePanel }

    /// The stacked info panel always comes with the chrome: it holds the way back out.
    private var chromeShown: Bool { model.chromeVisible || inlineInfoShown }

    var body: some View {
        HStack(spacing: 0) {
            stage
            if model.showInfo, usesSidePanel, let item = model.currentItem {
                Divider()
                InfoPanelView(item: item)
                    .frame(width: sidePanelWidth)
                    .dismissFade(.background, model.dismissal)
                    .transition(.move(edge: .trailing))
            }
        }
        .environment(model)
        #if os(iOS)
        // Photos hides the status bar under its info as well: the media runs to the top edge.
        .statusBarHidden(!chromeShown || inlineInfoShown)
        .persistentSystemOverlays(chromeShown ? .automatic : .hidden)
        // The viewer draws its own background, which a swipe down fades to reveal the grid.
        .presentationBackground(.clear)
        #else
        .toolbar { ViewerToolbar(model: model, onClose: onClose) }
        #endif
        #if DEBUG && os(macOS)
        .task { await ViewerDebugHooks.runActionsIfRequested() }
        #endif
        #if DEBUG
        .task {
            // Test hook: the current item (or every item) disappears from under the viewer.
            guard let drop = DebugHooks.drop else { return }
            try? await Task.sleep(for: .seconds(DebugHooks.dropAfter))
            guard !Task.isCancelled else { return }
            let remaining = drop == "all" ? [] : items.filter { $0.id != model.currentItem?.id }
            DebugHooks.trace("drop \(drop): \(items.count) -> \(remaining.count) items, phase=\(model.dismissal.phase)")
            if !model.setItems(remaining, preferredID: currentID) { closeWithNothingLeft() }
        }
        #endif
        .onChange(of: usesSidePanel, initial: true) { model.infoIsInline = !usesSidePanel }
        .onAppear { applyItems() }
        .onDisappear { model.releasePlayback() }
        .onChange(of: itemsSignature) { applyItems() }
        .onChange(of: currentID) { _, new in model.show(id: new) }
        .onChange(of: model.currentItem?.id) { _, new in
            if let new, new != currentID { currentID = new }
        }
    }

    private var stage: some View {
        ZStack {
            // Photos-style: system background with the chrome up, black when immersive.
            Rectangle()
                .fill(chromeShown ? AnyShapeStyle(.background) : AnyShapeStyle(Color.black))
                .dismissFade(.background, model.dismissal)
                .ignoresSafeArea()

            #if os(macOS)
            // The media stays inside the safe area: on the Mac that excludes the window
            // toolbar and the floating sidebar, which would otherwise cover part of it.
            VStack(spacing: 0) {
                ZStack {
                    if model.currentItem != nil {
                        ViewerPager(model: model, library: library, currentID: model.currentItem?.id,
                                    itemsVersion: model.itemsVersion)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                if chromeShown {
                    ViewerBottomBar(model: model)
                        .transition(.opacity)
                }
            }
            #else
            if let item = model.currentItem {
                GeometryReader { proxy in
                    // Swiping up (or the info button) on a portrait iPhone moves the media to
                    // the top of the screen and brings the info up underneath it.
                    let mediaHeight = inlineInfoShown
                        ? ViewerMath.infoMediaHeight(container: proxy.size, aspectRatio: aspectRatio(of: item))
                        : proxy.size.height
                    let pagerFrame = CGRect(origin: proxy.frame(in: .global).origin,
                                            size: CGSize(width: proxy.size.width, height: mediaHeight))
                    ZStack(alignment: .top) {
                        ViewerPager(model: model, library: library, currentID: item.id,
                                    itemsVersion: model.itemsVersion) { dismiss, velocity in
                            endDismissDrag(dismiss: dismiss, velocity: velocity, item: item)
                        }
                            .frame(height: mediaHeight)
                            .clipped()
                            .offset(y: model.infoDragOffset)
                            .modifier(dismissPose(of: item, in: pagerFrame))
                            .opacity(model.dismissal.phase == .fading ? 1 - model.dismissal.flightProgress : 1)
                            .allowsHitTesting(!model.dismissal.isLeaving)
                        if inlineInfoShown {
                            InfoPanelView(item: item)
                                .contentMargins(.top, 12, for: .scrollContent)
                                .contentMargins(.bottom, 32, for: .scrollContent)
                                .padding(.top, mediaHeight)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                    .onChange(of: pagerFrame, initial: true) {
                        stageFrame = pagerFrame
                        // Rotated or resized under the finger: the drag no longer means
                        // what it did, so it is taken back.
                        model.cancelDismissDrag()
                    }
                }
                .ignoresSafeArea()
            }

            // The bars fade with the distance dragged, not on a timer.
            ViewerChrome(model: model, onClose: close)
                .dismissFade(.bars, model.dismissal)
                .opacity(chromeShown ? 1 : 0)
                .allowsHitTesting(chromeShown && !model.dismissal.isActive)
                .accessibilityHidden(!chromeShown || model.dismissal.isActive)
            #endif

            ViewerKeyCommands(model: model, onClose: close)
        }
        .animation(.easeInOut(duration: 0.2), value: chromeShown)
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
    }

    #if os(iOS)
    private func aspectRatio(of item: MediaItem) -> CGFloat? {
        guard let width = item.pixelWidth, let height = item.pixelHeight, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }
    #endif

    private func applyItems() {
        // The current item's drive may have been unplugged: the model moves to the
        // nearest survivor, or reports that nothing is left.
        if !model.setItems(items, preferredID: currentID) { closeWithNothingLeft() }
    }

    private func closeWithNothingLeft() {
        #if os(iOS)
        // Mid-swipe the media is off its resting place, where the presenter's own closing
        // animation cannot start from: leave at once instead.
        if model.dismissal.isActive, let remove = dismissDestination.removeImmediately {
            remove()
            return
        }
        #endif
        onClose()
    }

    /// The close button and the Esc key. Nothing to do once a swipe is taking the viewer away.
    private func close() {
        guard !model.dismissal.isActive else { return }
        onClose()
    }
}

#if os(iOS)
// MARK: - Swipe down to dismiss

private extension MediaViewerView {
    /// Where the media sits in the pager when nothing was measured on the page itself.
    func fallbackMediaRect(of item: MediaItem, in size: CGSize) -> CGRect {
        let fitted = ViewerMath.fittedSize(content: CGSize(width: aspectRatio(of: item) ?? 1, height: 1), in: size)
        return CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// Size, place and clipping of the pager for the state of the swipe-down dismissal.
    /// - Parameter frame: the pager's frame at rest, in window coordinates.
    func dismissPose(of item: MediaItem, in frame: CGRect) -> DismissPoseEffect {
        let dismissal = model.dismissal
        let media = dismissal.mediaRect ?? fallbackMediaRect(of: item, in: frame.size)
        return DismissPoseEffect(
            translation: dismissal.translation,
            progress: dismissal.flightProgress,
            grab: dismissal.grab,
            container: frame.size,
            media: media,
            visible: dismissal.visibleRect ?? media,
            cell: dismissal.phase == .flying ? dismissal.cell?.offsetBy(dx: -frame.minX, dy: -frame.minY) : nil
        )
    }

    func endDismissDrag(dismiss: Bool, velocity: CGPoint, item: MediaItem) {
        guard dismiss, let remove = dismissDestination.removeImmediately else {
            model.cancelDismissDrag(velocity: velocity)
            // No way to leave without the presenter's own animation: it starts from rest.
            if dismiss { onClose() }
            return
        }
        model.commitDismissDrag(velocity: velocity, stage: stageFrame,
                                fallbackMedia: fallbackMediaRect(of: item, in: stageFrame.size),
                                cell: dismissDestination.cellFrame(), reduceMotion: reduceMotion, remove: remove)
    }
}
#endif
