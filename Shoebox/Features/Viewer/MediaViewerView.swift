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
/// Offline: video plays through the app's own player and never leaves the device (see
/// `VideoPlayback`). Share, Edit and Delete come from the presenter through `actions`.
struct MediaViewerView: View {
    let items: [MediaItem]
    @Binding var currentID: MediaItem.ID
    var actions: ViewerActions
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

    /// Where the info goes, as in Photos: beside the media on Mac and a landscape iPhone;
    /// under it on a portrait iPhone; in a card over it on iPad.
    private var infoStyle: ViewerInfoStyle {
        #if os(macOS)
        .side
        #else
        ViewerInfoStyle(isPad: UIDevice.current.userInterfaceIdiom == .pad,
                        regularWidth: horizontalSizeClass == .regular,
                        compactHeight: verticalSizeClass == .compact)
        #endif
    }

    private var usesSidePanel: Bool { infoStyle == .side }

    private var sidePanelWidth: CGFloat {
        #if os(iOS)
        if horizontalSizeClass != .regular { return 340 }
        #endif
        return 320
    }

    /// How far the info stacked under the media is in (portrait iPhone): 0 put away (or
    /// shown another way), 1 shown. Follows the finger during a drag.
    private var stackedInfoProgress: CGFloat { infoStyle == .stacked ? model.infoProgress : 0 }

    /// The stacked info panel always comes with the chrome: it holds the way back out. So
    /// does the floating card, which lives in the chrome.
    private var chromeShown: Bool {
        model.chromeVisible || stackedInfoProgress > 0 || (infoStyle == .floating && model.showInfo)
    }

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
        .statusBarHidden(!chromeShown || stackedInfoProgress >= 0.5)
        .persistentSystemOverlays(chromeShown ? .automatic : .hidden)
        // The viewer draws its own background, which a swipe down fades to reveal the grid.
        .presentationBackground(.clear)
        #else
        .toolbar { ViewerToolbar(model: model, actions: actions, onClose: onClose) }
        #endif
        #if DEBUG && os(macOS)
        .task { await ViewerDebugHooks.runActionsIfRequested() }
        #endif
        #if DEBUG
        .task {
            // Test hook: SHOEBOX_DEBUG_INFO=<0...1> poses the info that far in, as a drag
            // held there would (1 shows it, as the button does).
            guard let value = ProcessInfo.processInfo.environment["SHOEBOX_DEBUG_INFO"].flatMap(Double.init) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if value >= 1 {
                withAnimation(.interpolatingSpring(ViewerModel.infoSpring)) { model.showInfo = true }
            } else {
                model.beginInfoDrag()
                model.updateInfoDrag(translationY: -CGFloat(value) * model.infoTravel)
            }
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
        .onChange(of: infoStyle, initial: true) {
            model.infoIsInline = infoStyle == .stacked
            model.infoFloats = infoStyle == .floating
        }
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
                    let size = proxy.size
                    // Swiping up (or the info button) on a portrait iPhone moves the media to
                    // the top of the screen, filling its width, and brings the info up under it.
                    let infoMediaHeight = ViewerMath.infoMediaHeight(container: size, aspectRatio: aspectRatio(of: item))
                    let progress = stackedInfoProgress
                    let pagerFrame = CGRect(origin: proxy.frame(in: .global).origin, size: size)
                    ZStack(alignment: .top) {
                        ViewerPager(model: model, library: library, currentID: item.id,
                                    itemsVersion: model.itemsVersion) { dismiss, velocity in
                            endDismissDrag(dismiss: dismiss, velocity: velocity, item: item)
                        }
                            .frame(width: size.width, height: size.height)
                            .modifier(InfoRevealEffect(progress: progress, media: fallbackMediaRect(of: item, in: size),
                                                       container: size, mediaHeight: infoMediaHeight))
                            .offset(y: model.infoDragOffset)
                            .modifier(dismissPose(of: item, in: pagerFrame))
                            .opacity(model.dismissal.phase == .fading ? 1 - model.dismissal.flightProgress : 1)
                            .allowsHitTesting(!model.dismissal.isLeaving)
                        if infoStyle == .stacked {
                            // Always there in this layout, off the bottom edge while put away,
                            // so a drag can bring it in from any point.
                            InfoPanelView(item: item, isStacked: true, isActive: progress > 0)
                                .contentMargins(.top, 18, for: .scrollContent)
                                // Room for the button row, which stays over the panel.
                                .contentMargins(.bottom, 120, for: .scrollContent)
                                .frame(width: size.width, height: max(size.height - infoMediaHeight, 0))
                                .offset(y: ViewerMath.infoPanelTop(container: size, mediaHeight: infoMediaHeight,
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
                    .onChange(of: ViewerMath.infoTravel(container: size, mediaHeight: infoMediaHeight), initial: true) { _, travel in
                        model.infoTravel = travel
                    }
                }
                .ignoresSafeArea()
            }

            // The bars fade with the distance dragged, not on a timer.
            ViewerChrome(model: model, actions: actions, infoProgress: stackedInfoProgress,
                         showsInfoCard: infoStyle == .floating, onClose: close)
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

/// Clips the media to the band above the stacked info. At rest it clips nothing.
private nonisolated struct InfoRevealClip: Shape {
    var rect: CGRect?

    func path(in bounds: CGRect) -> Path {
        Path(rect ?? bounds.insetBy(dx: -4000, dy: -4000))
    }
}
#endif

/// How the viewer shows Info, as Photos does on each device.
enum ViewerInfoStyle: Equatable {
    /// Under the media, which moves up to make room (portrait iPhone).
    case stacked
    /// In a panel beside the media (Mac, landscape iPhone).
    case side
    /// In a card floating over the media, which stays where it is (iPad).
    case floating

    /// iPad at regular width floats it; a narrower iPad window falls back to the iPhone
    /// layouts. A large iPhone in landscape is regular width too, but keeps the panel.
    init(isPad: Bool, regularWidth: Bool, compactHeight: Bool) {
        if isPad && regularWidth {
            self = .floating
        } else if regularWidth || compactHeight {
            self = .side
        } else {
            self = .stacked
        }
    }
}
