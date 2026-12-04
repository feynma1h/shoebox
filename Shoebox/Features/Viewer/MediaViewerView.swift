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
    @State private var model = ViewerModel()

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

    /// Inspector beside the media on Mac and regular-width iPad; a sheet on iPhone.
    private var usesSidePanel: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    private var dismissProgress: CGFloat {
        ViewerMath.dismissProgress(translationY: model.dismissTranslation.height)
    }

    private var chromeShown: Bool { model.chromeVisible && !model.isDismissDragging }

    var body: some View {
        HStack(spacing: 0) {
            stage
            if model.showInfo, usesSidePanel, let item = model.currentItem {
                Divider()
                InfoPanelView(item: item)
                    .frame(width: 320)
                    .opacity(1 - dismissProgress)
                    .transition(.move(edge: .trailing))
            }
        }
        .environment(model)
        #if os(iOS)
        .sheet(isPresented: Binding(get: { model.showInfo && !usesSidePanel }, set: { model.showInfo = $0 })) {
            if let item = model.currentItem {
                InfoPanelView(item: item)
                    .environment(library)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .statusBarHidden(!chromeShown)
        .persistentSystemOverlays(chromeShown ? .automatic : .hidden)
        // Lets the grid show through while the viewer is dragged down to dismiss.
        .presentationBackground(.clear)
        #else
        .toolbar { ViewerToolbar(model: model, onClose: onClose) }
        #endif
        #if DEBUG && os(macOS)
        .task { await ViewerDebugHooks.runActionsIfRequested() }
        #endif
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
                .fill(model.chromeVisible ? AnyShapeStyle(.background) : AnyShapeStyle(Color.black))
                .opacity(1 - dismissProgress)
                .ignoresSafeArea()

            #if os(macOS)
            // The media stays inside the safe area: on the Mac that excludes the window
            // toolbar and the floating sidebar, which would otherwise cover part of it.
            VStack(spacing: 0) {
                ZStack {
                    if model.currentItem != nil {
                        ViewerPager(model: model, library: library, currentID: model.currentItem?.id,
                                    itemsVersion: model.itemsVersion, onClose: onClose)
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
            if model.currentItem != nil {
                ViewerPager(model: model, library: library, currentID: model.currentItem?.id,
                            itemsVersion: model.itemsVersion, onClose: onClose)
                    .scaleEffect(1 - 0.3 * dismissProgress)
                    .offset(model.dismissTranslation)
                    .ignoresSafeArea()
            }

            ViewerChrome(model: model, onClose: onClose)
                .opacity(chromeShown ? 1 : 0)
                .allowsHitTesting(chromeShown)
                .accessibilityHidden(!chromeShown)
            #endif

            ViewerKeyCommands(model: model, onClose: onClose)
        }
        .animation(.easeInOut(duration: 0.2), value: chromeShown)
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
    }

    private func applyItems() {
        // The current item's drive may have been unplugged: the model moves to the
        // nearest survivor, or reports that nothing is left.
        if !model.setItems(items, preferredID: currentID) { onClose() }
    }
}
