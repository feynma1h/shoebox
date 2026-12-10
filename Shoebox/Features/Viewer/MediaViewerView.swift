import SwiftUI

/// Full-window, one-up viewer for one item out of an ordered list.
///
/// The initializer is the contract with the library UI and must stay as is:
/// - `items`: the ordered list being browsed (same order as the grid).
/// - `currentID`: the item shown; the viewer updates it as the user pages, so
///   the grid can scroll to it on close.
/// - `actions`: buttons the presenter adds to the chrome (empty by default); see `ViewerActions`.
/// - `onClose`: ask the presenter to dismiss.
/// `Library` is read from the environment.
///
/// The bars are system toolbars (`ViewerToolbar`). The info (`InfoPanelView`) sits under
/// the media on an iPhone, which moves up to make room and follows the finger on a swipe
/// up; on iPad and the Mac it is a card floating over the media.
///
/// Offline: video plays through the app's own player and never leaves the device (see
/// `VideoPlayback`). Share, Edit and Delete come from the presenter through `actions`.
struct MediaViewerView: View {
    let items: [MediaItem]
    @Binding var currentID: MediaItem.ID
    var actions: ViewerActions
    var onClose: () -> Void

    @Environment(Library.self) private var library
    @State private var model = ViewerModel()
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.viewerDismissDestination) private var dismissDestination
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The pager's frame in window coordinates.
    @State private var stageFrame: CGRect = .zero
    /// The safe area (inside the bars) and the floating controls, in window coordinates.
    @State private var safeGeometry: SafeGeometry?
    @State private var floatingControlsFrame: CGRect?
    #endif
    /// The info card's width: grows with the reader's text size, as its rows do.
    @ScaledMetric(relativeTo: .body) private var infoCardWidth = Metrics.Viewer.Scaled.infoCardWidth

    init(items: [MediaItem], currentID: Binding<MediaItem.ID>, actions: ViewerActions = ViewerActions(),
         onClose: @escaping () -> Void) {
        self.items = items
        self._currentID = currentID
        self.actions = actions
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

    /// The info sits under the media: a narrow, tall window (iPhone in portrait). Anywhere
    /// wider it is a card over the media.
    private var infoIsStacked: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact && verticalSizeClass == .regular
        #else
        false
        #endif
    }

    /// How far the stacked info is in (0 with the info in a card).
    private var stackedInfoProgress: CGFloat { infoIsStacked ? model.infoProgress : 0 }

    /// The stacked info always comes with the chrome: it holds the way back out. So does
    /// the card.
    private var chromeShown: Bool {
        model.chromeVisible || stackedInfoProgress > 0 || (!infoIsStacked && model.showInfo)
    }

    var body: some View {
        viewer
            .environment(model)
            .onChange(of: infoIsStacked, initial: true) { _, stacked in model.infoIsStacked = stacked }
            #if os(iOS)
            // The media runs to the top edge under the stacked info.
            .statusBarHidden(!chromeShown || stackedInfoProgress >= 0.5)
            .persistentSystemOverlays(chromeShown ? .automatic : .hidden)
            // The viewer draws its own background, which a swipe down fades to reveal the grid.
            .presentationBackground(.clear)
            #endif
            #if DEBUG && os(macOS)
            .task { await ViewerDebugHooks.runActionsIfRequested() }
            #endif
            #if DEBUG
            .task {
                // Test hook: SHOEBOX_DEBUG_INFO=1 shows the info, as the button does.
                guard let value = ProcessInfo.processInfo.environment["SHOEBOX_DEBUG_INFO"].flatMap(Double.init),
                      value > 0 else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                withAnimation { model.showInfo = true }
            }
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
            .onAppear {
                model.onClose = close
                applyItems()
            }
            .onDisappear { model.releasePlayback() }
            .onChange(of: itemsSignature) { applyItems() }
            .onChange(of: currentID) { _, new in model.show(id: new) }
            .onChange(of: model.currentItem?.id) { _, new in
                if let new, new != currentID { currentID = new }
            }
    }

    #if os(iOS)
    private var actionsOnTop: Bool {
        ViewerChromeLayout.actionsOnTop(regularWidth: horizontalSizeClass == .regular,
                                        compactHeight: verticalSizeClass == .compact)
    }

    /// The bars go with the chrome, and while a swipe is taking the viewer away.
    private var barsShown: Bool { chromeShown && !model.dismissal.isActive }
    /// The top bar also goes half way through the stacked info coming in, where the media
    /// reaches the top edge; the bottom bar stays with its Info button.
    private var topBarShown: Bool { barsShown && stackedInfoProgress < 0.5 }

    private var viewer: some View {
        NavigationStack {
            stage
                .toolbar {
                    ViewerToolbar(model: model, actions: actions, actionsOnTop: actionsOnTop, onClose: close)
                }
                .toolbarVisibility(topBarShown ? .visible : .hidden, for: .navigationBar)
                .toolbarVisibility(barsShown ? .visible : .hidden, for: .bottomBar)
                .navigationBarTitleDisplayMode(.inline)
                // The grid shows through as a swipe down fades the viewer's own background.
                .containerBackground(.clear, for: .navigation)
        }
        .onChange(of: chromeLayout, initial: true) { _, layout in model.chromeLayout = layout }
    }

    /// The chrome's geometry as measured, for the Live Text button to keep clear of it.
    private var chromeLayout: ViewerChromeLayout? {
        guard let safeGeometry else { return nil }
        return ViewerChromeLayout(bounds: safeGeometry.bounds, safeFrame: safeGeometry.frame,
                                  floatingControls: chromeShown ? floatingControlsFrame : nil)
    }
    #else
    private var viewer: some View {
        stage
            .toolbar { ViewerToolbar(model: model, actions: actions, onClose: onClose) }
    }
    #endif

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
            // Nothing sits below it: a video brings the system player's own floating
            // controls, and the arrow keys, the trackpad and the edge buttons page.
            ZStack {
                if model.currentItem != nil {
                    ViewerPager(model: model, library: library, currentID: model.currentItem?.id,
                                itemsVersion: model.itemsVersion)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            infoCard
            #else
            if let item = model.currentItem {
                GeometryReader { proxy in
                    let size = proxy.size
                    let pagerFrame = CGRect(origin: proxy.frame(in: .global).origin, size: size)
                    // With the info stacked, the media moves to the top, filling the width,
                    // as tall as its shape asks (within limits), and the info comes up under it.
                    let mediaHeight = ViewerMath.infoMediaHeight(container: size, aspectRatio: aspectRatio(of: item))
                    let progress = stackedInfoProgress
                    ZStack(alignment: .top) {
                        ViewerPager(model: model, library: library, currentID: item.id,
                                    itemsVersion: model.itemsVersion) { dismiss, velocity in
                            endDismissDrag(dismiss: dismiss, velocity: velocity, item: item)
                        }
                        .frame(width: size.width, height: size.height)
                        .modifier(InfoRevealEffect(progress: progress, media: fallbackMediaRect(of: item, in: size),
                                                   container: size, mediaHeight: mediaHeight))
                        .modifier(dismissPose(of: item, in: pagerFrame))
                        .opacity(model.dismissal.phase == .fading ? 1 - model.dismissal.flightProgress : 1)
                        .allowsHitTesting(!model.dismissal.isLeaving)

                        if infoIsStacked {
                            // Always there in this layout, off the bottom edge while put away,
                            // so a drag can bring it in from any point.
                            InfoPanelView(item: item, style: .stacked, isActive: progress > 0)
                                .frame(width: size.width, height: max(size.height - mediaHeight, 0))
                                .offset(y: ViewerMath.infoPanelTop(container: size, mediaHeight: mediaHeight,
                                                                   progress: progress))
                                .allowsHitTesting(progress > 0 && !model.dismissal.isActive)
                                .accessibilityHidden(progress == 0)
                        }
                    }
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .onChange(of: pagerFrame, initial: true) {
                        stageFrame = pagerFrame
                        // Rotated or resized under the finger: the drag no longer means
                        // what it did, so it is taken back.
                        model.cancelDismissDrag()
                    }
                    .onChange(of: ViewerMath.infoTravel(container: size, mediaHeight: mediaHeight), initial: true) { _, travel in
                        model.infoTravel = travel
                    }
                }
                // Full screen, under the bars, the status bar and the home indicator.
                .ignoresSafeArea()
            }

            // Over the media at the bottom of the safe area, just above the bottom bar. They
            // come and go with the bars, in the same animation; a transition (rather than a
            // fade in place) keeps them where they were while they go, instead of sliding
            // down as the bars leave the safe area.
            // Under the stacked info they are gone half way in, so they never sit over the
            // rising panel.
            if chromeShown {
                ViewerFloatingControls(model: model)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { floatingControlsFrame = $0 }
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .opacity(max(0, 1 - stackedInfoProgress * 2))
                    .allowsHitTesting(!model.dismissal.isActive && stackedInfoProgress < 0.5)
                    .accessibilityHidden(model.dismissal.isActive || stackedInfoProgress >= 0.5)
                    .transition(.opacity)
            }

            if !infoIsStacked {
                infoCard
                    // Above the floating controls, which stay usable beside it.
                    .padding(.bottom, chromeShown ? floatingControlsFrame?.height ?? 0 : 0)
            }
            #endif

            ViewerKeyCommands(model: model, onClose: close)
        }
        #if os(iOS)
        .background {
            Color.clear
                .onGeometryChange(for: SafeGeometry.self) { proxy in
                    SafeGeometry(frame: proxy.frame(in: .global), insets: proxy.safeAreaInsets)
                } action: { safeGeometry = $0 }
        }
        #endif
    }

    /// Info as a card in the top-trailing corner of the safe area, over the media, which
    /// stays where it is. As tall as its content, up to the room there is.
    @ViewBuilder
    private var infoCard: some View {
        if model.showInfo, let item = model.currentItem {
            GeometryReader { proxy in
                InfoPanelView(item: item, style: .card(maxHeight: proxy.size.height))
                    .frame(width: min(infoCardWidth, proxy.size.width))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
            .padding()
            .dismissFade(.bars, model.dismissal)
            .transition(.opacity)
        }
    }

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
/// The safe area's frame and its insets from the viewer's edges, in window coordinates.
private nonisolated struct SafeGeometry: Equatable, Sendable {
    var frame: CGRect
    var insets: EdgeInsets

    /// The whole viewer: the safe area grown by its insets.
    var bounds: CGRect {
        CGRect(x: frame.minX - insets.leading, y: frame.minY - insets.top,
               width: frame.width + insets.leading + insets.trailing,
               height: frame.height + insets.top + insets.bottom)
    }
}

// MARK: - Swipe down to dismiss

private extension MediaViewerView {
    func aspectRatio(of item: MediaItem) -> CGFloat? {
        guard let width = item.pixelWidth, let height = item.pixelHeight, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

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

#if os(iOS)
// MARK: - Info stacked under the media

/// Draws the pager for the stacked info's progress: the media aspect-fitted on the whole
/// screen at 0, aspect-filling the band above the panel at 1 (cropped, edge to edge),
/// along a straight line in between. Animatable in the progress, so the settling spring
/// moves along the same path as the finger did.
@Animatable
struct InfoRevealEffect: ViewModifier {
    var progress: CGFloat
    /// The media's aspect-fitted frame on the full stage.
    @AnimatableIgnored var media: CGRect
    @AnimatableIgnored var container: CGSize
    /// Height of the band above the panel with the info shown.
    @AnimatableIgnored var mediaHeight: CGFloat

    func body(content: Content) -> some View {
        let reveal = ViewerMath.infoRevealPose(media: media, container: container, mediaHeight: mediaHeight,
                                               progress: progress)
        content
            .scaleEffect(reveal.pose.scale)
            .offset(reveal.pose.offset)
            .mask { InfoRevealClip(rect: progress > 0 ? reveal.clip : nil) }
    }
}

/// Clips the media to the band above the stacked info. At rest it clips nothing: the mask
/// then reaches a whole size past the media on every side.
private nonisolated struct InfoRevealClip: Shape {
    var rect: CGRect?

    func path(in bounds: CGRect) -> Path {
        Path(rect ?? bounds.insetBy(dx: -bounds.width, dy: -bounds.height))
    }
}
#endif
