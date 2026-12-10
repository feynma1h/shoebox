import SwiftUI
import VisionKit

/// What the viewer-wide gestures are doing, for the Live Text layer to stay out of their way.
struct ViewerAnalysisGestureContext {
    var isDismissing = false
    var isDraggingInfo = false
}

extension ViewerModel {
    var analysisGestureContext: ViewerAnalysisGestureContext {
        ViewerAnalysisGestureContext(isDismissing: dismissal.isActive,
                                     isDraggingInfo: isDraggingInfo)
    }
}

#if os(iOS)
import UIKit

/// A view carrying the Live Text / subject-lifting interaction over some media: a photo
/// (`PhotoAnalysisLayer`) or a paused video frame (`VideoFrameAnalysisView`).
/// Subclasses say where the media is drawn; this class keeps the interaction in step.
class AnalysisInteractionHostView: UIView, ImageAnalysisInteractionDelegate {
    var viewerGestures: () -> ViewerAnalysisGestureContext = { ViewerAnalysisGestureContext() }
    /// Where the viewer's controls are, measured by the viewer: the Live Text button keeps
    /// clear of them. Nil until measured.
    var chromeLayout: ViewerChromeLayout? {
        didSet { if chromeLayout != oldValue { updateLiveTextInsets() } }
    }

    private var interaction: ImageAnalysisInteraction?
    private var liveTextButtonVisible = false

    /// Where the media is drawn now, in this view's coordinates (nil: nothing drawn yet).
    var contentRectInSelf: CGRect? { nil }

    func setAnalysis(_ analysis: ImageAnalysis?) {
        guard let analysis else {
            if interaction?.analysis != nil {
                interaction?.analysis = nil
                interaction?.resetTextSelection()
            }
            return
        }
        guard ViewerImageAnalyzer.isSupported else { return }
        let interaction = self.interaction ?? makeInteraction()
        if interaction.analysis !== analysis {
            interaction.analysis = analysis
            interaction.setSupplementaryInterfaceHidden(!liveTextButtonVisible, animated: false)
        }
    }

    func setLiveTextButtonVisible(_ visible: Bool) {
        guard visible != liveTextButtonVisible else { return }
        liveTextButtonVisible = visible
        interaction?.setSupplementaryInterfaceHidden(!visible, animated: true)
        // Leaving Live Text mode with the chrome, as Photos does.
        if !visible { interaction?.selectableItemsHighlighted = false }
    }

    private func makeInteraction() -> ImageAnalysisInteraction {
        let interaction = ImageAnalysisInteraction(self)
        // Never .visualLookUp: it needs Apple's servers.
        interaction.preferredInteractionTypes = [.imageSubject, .textSelection, .dataDetectors]
        interaction.setSupplementaryInterfaceHidden(!liveTextButtonVisible, animated: false)
        addInteraction(interaction)
        self.interaction = interaction
        updateLiveTextInsets()
        return interaction
    }

    /// The media moved or was resized on screen.
    func contentGeometryDidChange() {
        guard let interaction else { return }
        interaction.setContentsRectNeedsUpdate()
        updateLiveTextInsets()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLiveTextInsets()
        contentGeometryDidChange()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLiveTextInsets()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        updateLiveTextInsets()
    }

    private func updateLiveTextInsets() {
        guard let interaction, let window, let layout = chromeLayout else { return }
        // The clearance is measured from the viewer's edges (window coordinates): take off
        // however much of the viewer this view leaves uncovered on each side.
        let viewerClearance = ViewerImageAnalysisRules.liveTextClearance(layout: layout)
        let frameInWindow = convert(bounds, to: window)
        let viewer = layout.bounds
        let clearance = ViewerImageAnalysisRules.Insets(
            top: viewerClearance.top - (frameInWindow.minY - viewer.minY),
            leading: viewerClearance.leading - (frameInWindow.minX - viewer.minX),
            bottom: viewerClearance.bottom - (viewer.maxY - frameInWindow.maxY),
            trailing: viewerClearance.trailing - (viewer.maxX - frameInWindow.maxX))
        let insets = ViewerImageAnalysisRules.liveTextInsets(clearance: clearance, content: contentRectInSelf ?? bounds,
                                                             bounds: bounds)
        let edges = UIEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
        if interaction.supplementaryInterfaceContentInsets != edges {
            interaction.supplementaryInterfaceContentInsets = edges
        }
    }

    // MARK: Gestures

    /// The state of the gestures that a press must not interrupt.
    func localGestureState() -> ViewerImageAnalysisRules.GestureState {
        let viewer = viewerGestures()
        return ViewerImageAnalysisRules.GestureState(isPageScrolling: isPageScrolling,
                                                     isDismissing: viewer.isDismissing,
                                                     isDraggingInfo: viewer.isDraggingInfo)
    }

    /// The pager's own scroll view (not a zooming one) is moving between pages.
    private var isPageScrolling: Bool {
        var ancestor = superview
        while let view = ancestor {
            if let scrollView = view as? UIScrollView, !(scrollView is ZoomingScrollView) {
                return scrollView.isDragging || scrollView.isDecelerating
            }
            ancestor = view.superview
        }
        return false
    }

    /// Whether a single tap at `point` (in this view) toggles the chrome rather than
    /// acting on the Live Text layer.
    func tapTogglesChrome(at point: CGPoint) -> Bool {
        guard let interaction, interaction.analysis != nil else { return true }
        return ViewerImageAnalysisRules.tapTogglesChrome(
            hasActiveTextSelection: interaction.hasActiveTextSelection,
            textIsSelectable: interaction.selectableItemsHighlighted,
            textAtPoint: interaction.hasText(at: point),
            dataDetectorAtPoint: interaction.hasDataDetector(at: point),
            liveTextButtonAtPoint: interaction.hasSupplementaryInterface(at: point))
    }

    /// A press is lifting a subject (or selecting text): the viewer's own drags keep off.
    var isAnalysisGestureActive: Bool {
        guard let interaction, interaction.analysis != nil else { return false }
        if !interaction.highlightedSubjects.isEmpty { return true }
        // The interaction's recognisers live on this view; the photo's own are on the scroll view.
        return gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false
    }

    // MARK: ImageAnalysisInteractionDelegate

    func contentsRect(for interaction: ImageAnalysisInteraction) -> CGRect {
        guard let rect = contentRectInSelf else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return ViewerImageAnalysisRules.contentsRect(of: rect, in: bounds)
    }

    func interaction(_ interaction: ImageAnalysisInteraction, shouldBeginAt point: CGPoint,
                     for interactionType: ImageAnalysisInteraction.InteractionTypes) -> Bool {
        ViewerImageAnalysisRules.interactionMayBegin(localGestureState())
    }
}

// MARK: - Paused video frame

/// Clear view laid over a paused video, carrying the analysis of the frame on screen.
/// It draws nothing itself (the player layer underneath still shows the frame), so
/// resuming never shows a different picture for an instant.
final class VideoFrameAnalysisView: AnalysisInteractionHostView {
    var videoSize: CGSize = .zero {
        didSet { if videoSize != oldValue { contentGeometryDidChange() } }
    }
    var onSingleTap: () -> Void = {}

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = tapCoordination
        addGestureRecognizer(tap)
        tapCoordination.onTouchDown = { [weak self] touch in
            guard let self else { return }
            self.tapTogglesChromeAtTouchDown = self.tapTogglesChrome(at: touch.location(in: self))
        }
    }

    private let tapCoordination = SimultaneousWithAncestorsDelegate()
    private var tapTogglesChromeAtTouchDown = true

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var contentRectInSelf: CGRect? {
        let rect = ViewerImageAnalysisRules.aspectFitRect(contentSize: videoSize, in: bounds)
        return rect.isEmpty ? nil : rect
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        if tapTogglesChromeAtTouchDown, tapTogglesChrome(at: recognizer.location(in: self)) { onSingleTap() }
    }
}

struct VideoFrameAnalysisOverlay: UIViewRepresentable {
    let analysis: ImageAnalysis
    let videoSize: CGSize
    var showsLiveTextButton: Bool
    var chromeLayout: ViewerChromeLayout?
    var viewerGestures: () -> ViewerAnalysisGestureContext
    var onSingleTap: () -> Void

    func makeUIView(context: Context) -> VideoFrameAnalysisView { VideoFrameAnalysisView() }

    func updateUIView(_ view: VideoFrameAnalysisView, context: Context) {
        view.videoSize = videoSize
        view.viewerGestures = viewerGestures
        view.onSingleTap = onSingleTap
        view.chromeLayout = chromeLayout
        view.setLiveTextButtonVisible(showsLiveTextButton)
        view.setAnalysis(analysis)
    }

    static func dismantleUIView(_ view: VideoFrameAnalysisView, coordinator: ()) {
        view.setAnalysis(nil)
    }
}
#endif

#if os(macOS)
import AppKit

/// Shoebox's own actions for the item under a right-click, as in Photos for Mac:
/// Share, Copy, Duplicate, then Delete (with the usual confirmation).
struct ViewerMediaMenu {
    var shareURL: URL?
    var writeAccess: WriteAccess
    var copy: () -> Void
    var duplicate: () -> Void
    var requestDelete: () -> Void
    var explainWriteAccess: () -> Void

    @MainActor
    static func make(item: MediaItem, library: Library, actions: MediaActionController?) -> ViewerMediaMenu {
        ViewerMediaMenu(
            shareURL: library.url(for: item),
            writeAccess: library.writeAccess(for: item.sourceID),
            copy: {
                if let actions { actions.copy(item) } else { Task { try? await library.copyToPasteboard(item) } }
            },
            duplicate: {
                if let actions { actions.duplicate(item) } else { Task { try? await library.duplicate(item) } }
            },
            requestDelete: { actions?.requestDelete(item) },
            explainWriteAccess: { actions?.explainWriteAccess(for: item.sourceID) })
    }
}

/// Builds the media's context menu: the VisionKit items that are offered for the point
/// (Copy Subject, Share Subject, Live Text's own), minus Look Up and the whole-image
/// Copy / Share that Shoebox's own items replace, then Shoebox's actions.
enum ViewerContextMenuBuilder {
    /// VisionKit items that never appear: Look Up needs Apple's servers; the image-wide
    /// Copy and Share would only copy the decoded bitmap, where Shoebox's copy the file.
    static let excludedTags: Set<Int> = [
        ImageAnalysisOverlayView.MenuTag.lookupItem,
        ImageAnalysisOverlayView.MenuTag.copyImage,
        ImageAnalysisOverlayView.MenuTag.shareImage,
    ]

    /// Marks Shoebox's own items, so a menu that VisionKit built on top of the host's
    /// menu (which already holds them) does not get them twice.
    static let shoeboxItem = NSUserInterfaceItemIdentifier("shoebox.viewer.menu")

    static func menu(visionKitItems: [NSMenuItem], actions: ViewerMediaMenu?) -> NSMenu {
        let menu = NSMenu()
        var kept = visionKitItems.filter { $0.identifier != shoeboxItem && !excludedTags.contains($0.tag) && !isLookUp($0) }
        // No separator at the start or end, and never two in a row.
        while kept.first?.isSeparatorItem == true { kept.removeFirst() }
        while kept.last?.isSeparatorItem == true { kept.removeLast() }
        var previousWasSeparator = false
        for item in kept {
            if item.isSeparatorItem, previousWasSeparator { continue }
            previousWasSeparator = item.isSeparatorItem
            item.menu?.removeItem(item)
            menu.addItem(item)
        }
        guard let actions else { return menu }
        let firstOwn = menu.items.count
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if let url = actions.shareURL {
            let share = NSSharingServicePicker(items: [url]).standardShareMenuItem
            menu.addItem(share)
        }
        menu.addItem(ClosureMenuItem.make(title: String(localized: "Copy"), action: actions.copy))
        let duplicate = ClosureMenuItem.make(title: String(localized: "Duplicate"), action: actions.duplicate)
        duplicate.isEnabled = actions.writeAccess.isAllowed
        menu.addItem(duplicate)
        menu.addItem(.separator())
        switch actions.writeAccess {
        case .needsGrant:
            menu.addItem(ClosureMenuItem.make(title: String(localized: "Allow Changes…"), action: actions.explainWriteAccess))
        case .readOnly:
            menu.addItem(ClosureMenuItem.make(title: String(localized: "Drive Is Read-Only…"), action: actions.explainWriteAccess))
        case .allowed, .unavailable:
            break
        }
        let delete = ClosureMenuItem.make(title: String(localized: "Delete"), action: actions.requestDelete)
        delete.isEnabled = actions.writeAccess.isAllowed
        menu.addItem(delete)
        for item in menu.items[firstOwn...] { item.identifier = shoeboxItem }
        menu.autoenablesItems = false
        return menu
    }

    /// Belt and braces for Look Up items that might come without the tag.
    private static func isLookUp(_ item: NSMenuItem) -> Bool {
        item.title.hasPrefix(String(localized: "Look Up"))
    }
}

/// Menu items that run a closure. The item keeps its target alive through
/// `representedObject` (its `target` is weak).
enum ClosureMenuItem {
    static func make(title: String, action handler: @escaping () -> Void) -> NSMenuItem {
        let target = Target(handler)
        let item = NSMenuItem(title: title, action: #selector(Target.run), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }

    private final class Target: NSObject {
        let handler: () -> Void
        init(_ handler: @escaping () -> Void) { self.handler = handler }
        @objc func run() { handler() }
    }
}

/// Keeps an `ImageAnalysisOverlayView` over some media in a host view: a photo
/// (`ZoomingScrollView`) or a paused video frame (`VideoFrameAnalysisNSView`).
final class AnalysisOverlayController: NSObject, ImageAnalysisOverlayViewDelegate {
    private weak var host: NSView?
    private var overlay: ImageAnalysisOverlayView?
    /// Where the media is drawn, in the host's coordinates.
    var contentRect: () -> CGRect? = { nil }
    var mayBegin: () -> Bool = { true }
    var menuActions: ViewerMediaMenu?

    init(host: NSView) {
        self.host = host
    }

    var hasAnalysis: Bool { overlay?.analysis != nil }

    func setAnalysis(_ analysis: ImageAnalysis?) {
        guard let analysis else {
            if let overlay, overlay.analysis != nil {
                overlay.analysis = nil
                overlay.resetSelection()
            }
            return
        }
        guard ViewerImageAnalyzer.isSupported, let host else { return }
        let overlay = self.overlay ?? {
            let overlay = ImageAnalysisOverlayView(self)
            // Never .visualLookUp: it needs Apple's servers.
            overlay.preferredInteractionTypes = [.imageSubject, .textSelection, .dataDetectors]
            overlay.frame = host.bounds
            overlay.autoresizingMask = [.width, .height]
            host.addSubview(overlay, positioned: .above, relativeTo: nil)
            self.overlay = overlay
            return overlay
        }()
        if overlay.analysis !== analysis {
            overlay.analysis = analysis
            #if DEBUG
            AnalysisDebugProbe.runIfRequested(overlay: overlay, host: host)
            #endif
        }
    }

    func contentGeometryDidChange() {
        guard let overlay, let host else { return }
        // A scroll view does not resize extra subviews by itself.
        if overlay.frame != host.bounds { overlay.frame = host.bounds }
        overlay.setContentsRectNeedsUpdate()
    }

    /// Whether a mouse-down at `windowPoint` belongs to the overlay (the Live Text button,
    /// text to select, a data detector, or clearing a selection). The overlay passes the
    /// events on to the host as well, so the host then neither pans, zooms nor toggles
    /// the chrome. Ask on mouse-down: by mouse-up the overlay may have cleared its selection.
    func ownsMouseDown(at windowPoint: NSPoint) -> Bool {
        guard let overlay, overlay.analysis != nil else { return false }
        // VisionKit's points run from the top left, like its contents rect.
        var point = overlay.convert(windowPoint, from: nil)
        if !overlay.isFlipped { point.y = overlay.bounds.maxY - point.y }
        return !ViewerImageAnalysisRules.tapTogglesChrome(
            hasActiveTextSelection: overlay.hasActiveTextSelection,
            textIsSelectable: true,
            textAtPoint: overlay.hasText(at: point),
            dataDetectorAtPoint: overlay.hasDataDetector(at: point),
            liveTextButtonAtPoint: overlay.hasSupplementaryInterface(at: point))
    }

    /// The host's own menu when the overlay does not handle the click (no analysis yet).
    func fallbackMenu() -> NSMenu? {
        guard menuActions != nil else { return nil }
        let menu = ViewerContextMenuBuilder.menu(visionKitItems: [], actions: menuActions)
        #if DEBUG
        AnalysisDebugProbe.log(menu, label: "host fallback")
        #endif
        return menu
    }

    // MARK: ImageAnalysisOverlayViewDelegate

    func contentsRect(for overlayView: ImageAnalysisOverlayView) -> CGRect {
        guard let host, let rect = contentRect() else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        // VisionKit measures from the overlay's top left; the hosts here are flipped views,
        // and converting into the overlay takes care of it either way.
        var content = overlayView.convert(rect, from: host)
        var bounds = overlayView.bounds
        if !overlayView.isFlipped {
            content.origin.y = bounds.maxY - content.maxY
            bounds.origin.y = 0
        }
        return ViewerImageAnalysisRules.contentsRect(of: content, in: bounds)
    }

    func overlayView(_ overlayView: ImageAnalysisOverlayView, shouldBeginAt point: CGPoint,
                     forAnalysisType analysisType: ImageAnalysisOverlayView.InteractionTypes) -> Bool {
        mayBegin()
    }

    func overlayView(_ overlayView: ImageAnalysisOverlayView, updatedMenuFor menu: NSMenu,
                     for event: NSEvent, at point: CGPoint) -> NSMenu {
        #if DEBUG
        AnalysisDebugProbe.log(menu, label: "visionkit in")
        #endif
        return ViewerContextMenuBuilder.menu(visionKitItems: menu.items, actions: menuActions)
    }

    #if DEBUG
    func overlayView(_ overlayView: ImageAnalysisOverlayView, willOpen menu: NSMenu) {
        AnalysisDebugProbe.menuWillOpen(menu)
    }
    #endif
}

/// Over a video on the Mac, between the picture and the player's controls: a double-click
/// closes the viewer (a single click does nothing), a right-click shows the media menu,
/// and on a paused frame the overlay brings Live Text and subject lifting. Draws nothing:
/// the player still shows the frame.
final class VideoFrameAnalysisNSView: NSView {
    var videoSize: CGSize = .zero {
        didSet { if videoSize != oldValue { controller.contentGeometryDidChange() } }
    }
    var onDoubleClick: () -> Void = {}
    private(set) lazy var controller: AnalysisOverlayController = {
        let controller = AnalysisOverlayController(host: self)
        controller.contentRect = { [weak self] in
            guard let self else { return nil }
            let rect = ViewerImageAnalysisRules.aspectFitRect(contentSize: self.videoSize, in: self.bounds)
            return rect.isEmpty ? nil : rect
        }
        return controller
    }()

    override func layout() {
        super.layout()
        controller.contentGeometryDidChange()
    }

    /// Not on the system player's controls, which sit above this view.
    private lazy var doubleClicks = ViewerDoubleClickMonitor(
        view: self, ownedByLiveText: { [weak self] in self?.controller.ownsMouseDown(at: $0) ?? false },
        action: { [weak self] in self?.onDoubleClick() })

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        doubleClicks.windowDidChange()
    }

    override func menu(for event: NSEvent) -> NSMenu? { controller.fallbackMenu() }
}

/// The Mac viewer's double-click, which closes it. VisionKit's views (and the system
/// player's) take the clicks over the media before the view underneath sees them, so it is
/// read from the window's events: a double-click that lands on `view` or inside it, and
/// not on Live Text, where a double-click selects a word.
@MainActor
final class ViewerDoubleClickMonitor {
    private weak var view: NSView?
    private let ownedByLiveText: (NSPoint) -> Bool
    private let action: () -> Void
    private var monitor: Any?

    init(view: NSView, ownedByLiveText: @escaping (NSPoint) -> Bool, action: @escaping () -> Void) {
        self.view = view
        self.ownedByLiveText = ownedByLiveText
        self.action = action
    }

    /// Call from the view's `viewDidMoveToWindow`: listens only while the view is in a window.
    func windowDidChange() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard view?.window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            self?.notice(event)
            return event
        }
    }

    private func notice(_ event: NSEvent) {
        guard event.clickCount == 2, let view, let window = view.window, event.window === window,
              let root = window.contentView?.superview,
              let hit = root.hitTest(root.convert(event.locationInWindow, from: root.superview)),
              hit === view || hit.isDescendant(of: view),
              !ownedByLiveText(event.locationInWindow) else { return }
        // After the event is handled: closing takes the view away.
        DispatchQueue.main.async { [action] in action() }
    }
}

struct VideoFrameAnalysisOverlay: NSViewRepresentable {
    let analysis: ImageAnalysis?
    let videoSize: CGSize
    var menuActions: ViewerMediaMenu
    var onDoubleClick: () -> Void

    func makeNSView(context: Context) -> VideoFrameAnalysisNSView { VideoFrameAnalysisNSView() }

    func updateNSView(_ view: VideoFrameAnalysisNSView, context: Context) {
        view.videoSize = videoSize
        view.onDoubleClick = onDoubleClick
        view.controller.menuActions = menuActions
        view.controller.setAnalysis(analysis)
    }

    static func dismantleNSView(_ view: VideoFrameAnalysisNSView, coordinator: ()) {
        view.controller.setAnalysis(nil)
    }
}
#if DEBUG
/// Test hook: `SHOEBOX_DEBUG_ANALYSIS_PROBE=<x>:<y>` (fractions of the media view, origin
/// top left) logs, two seconds after the first analysis lands, the subjects VisionKit
/// finds and the context menu a right-click at that point would show, so scripts can
/// check them without a real right-click. Needs `SHOEBOX_DEBUG_TRACE=1`.
enum AnalysisDebugProbe {
    private static var didRun = false
    private(set) static var isProbing = false

    static func log(_ menu: NSMenu, label: String) {
        guard isProbing else { return }
        for item in menu.items {
            DebugHooks.trace("probe \(label) '\(item.isSeparatorItem ? "---" : item.title)' tag=\(item.tag) enabled=\(item.isEnabled)")
        }
    }

    /// Logs the menu that is about to show, then closes it again.
    static func menuWillOpen(_ menu: NSMenu) {
        guard isProbing else { return }
        log(menu, label: "shown")
        isProbing = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { menu.cancelTracking() }
    }

    static func runIfRequested(overlay: ImageAnalysisOverlayView, host: NSView) {
        guard !didRun, let spec = ProcessInfo.processInfo.environment["SHOEBOX_DEBUG_ANALYSIS_PROBE"] else { return }
        let numbers = spec.split(separator: ":").compactMap { Double($0) }
        guard numbers.count == 2 else { return }
        didRun = true
        Task { [weak overlay, weak host] in
            try? await Task.sleep(for: .seconds(2))
            guard let overlay, let host, let window = host.window else { return }
            let subjects = await overlay.subjects
            DebugHooks.trace("probe subjects=\(subjects.count) bounds=\(subjects.map(\.bounds))")
            let inHost = CGPoint(x: host.bounds.width * numbers[0],
                                 y: host.isFlipped ? host.bounds.height * numbers[1] : host.bounds.height * (1 - numbers[1]))
            let location = host.convert(inHost, to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: location, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            isProbing = true
            window.sendEvent(event)
        }
    }
}
#endif
#endif
