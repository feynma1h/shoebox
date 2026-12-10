import SwiftUI

/// Non-destructive editor in the manner of Photos' Edit: for photos Adjust, Filters and
/// Crop, for videos also the trim. Done stores the recipe (see `EditStore`); the file on the
/// drive is never touched. Present it full screen on iPhone and iPad; on the Mac it takes the
/// viewer's place in the window, as Photos for Mac's editor does. `onClose` is called after
/// Done, Cancel or (on iPhone and iPad) Revert.
struct EditorView: View {
    let item: MediaItem
    /// The picture on screen when the editor opens (see `EditorModel.placeholder`).
    var placeholder: CGImage? = nil
    /// Where that picture's page was, in window coordinates (see `EditorModel.handoffFrame`).
    var handoffFrame: CGRect? = nil
    let onClose: () -> Void

    var body: some View {
        Group {
            switch item.kind {
            case .photo: PhotoEditorView(item: item, placeholder: placeholder, handoffFrame: handoffFrame, onClose: onClose)
            case .video: VideoEditorView(item: item, onClose: onClose)
            }
        }
        #if os(macOS)
        // Photos for Mac edits in its dark appearance, whatever the system's. Set on the window
        // and given back when the editor goes (`preferredColorScheme` leaves the window dark).
        .background(EditorDarkWindow())
        #endif
    }
}

/// Where the Mac viewer's pages are on screen, so the editor can take the photo from exactly
/// there and give it back (see `EditorModel.handoffFrame`). Not observed: reading it never
/// redraws anything.
@MainActor
final class EditorHandoff {
    private(set) var frames: [MediaItem.ID: CGRect] = [:]

    fileprivate func record(_ frame: CGRect, for id: MediaItem.ID) { frames[id] = frame }
}

/// The library's sidebar while the Mac editor is open: hidden, as Photos for Mac hides it,
/// then given back as it was (one the reader had hidden stays hidden). Call `hide` and
/// `restore` inside the editor's opening and closing animations.
struct EditorLibrarySidebar: DynamicProperty {
    @Environment(\.librarySidebar) private var sidebar
    @State private var before: NavigationSplitViewVisibility?

    func hide() {
        #if os(macOS)
        guard let sidebar, before == nil else { return }
        before = sidebar.wrappedValue
        sidebar.wrappedValue = .detailOnly
        #endif
    }

    func restore() {
        #if os(macOS)
        guard let sidebar, let before else { return }
        sidebar.wrappedValue = before
        self.before = nil
        #endif
    }
}

extension EnvironmentValues {
    /// Set by the Mac viewer; its pages record where they are in it.
    @Entry var editorHandoff: EditorHandoff? = nil
}

extension View {
    /// A viewer page showing `id`: records its frame in the window for the editor.
    func editorHandoff(id: MediaItem.ID) -> some View {
        modifier(EditorHandoffRecorder(id: id))
    }
}

private struct EditorHandoffRecorder: ViewModifier {
    let id: MediaItem.ID
    @Environment(\.editorHandoff) private var handoff

    func body(content: Content) -> some View {
        if let handoff {
            content.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { handoff.record($0, for: id) }
        } else {
            content
        }
    }
}

/// The photo editor: Adjust, Filters and Crop.
private struct PhotoEditorView: View {
    let item: MediaItem
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @State private var model: EditorModel
    @State private var confirmingRevert = false
    @State private var isSavingCopy = false
    @State private var saveCopyError: String?
    /// The controls' column beside the picture (wide windows; the top bar hides it). Opened
    /// from the Mac viewer it slides in as the photo moves to its place.
    @State private var showsControls: Bool
    @State private var isSettlingHandoff = false
    private var librarySidebar = EditorLibrarySidebar()
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isRegular: Bool { sizeClass == .regular }
    #else
    private var isRegular: Bool { true }
    #endif

    init(item: MediaItem, placeholder: CGImage?, handoffFrame: CGRect?, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _model = State(initialValue: EditorModel(item: item, placeholder: placeholder, handoffFrame: handoffFrame))
        _showsControls = State(initialValue: handoffFrame == nil)
    }

    var body: some View {
        content
            .onAppear {
                // Without the move from the viewer, the sidebar goes on its own.
                if model.handoffFrame == nil { withAnimation(.smooth) { librarySidebar.hide() } }
            }
            .onDisappear { librarySidebar.restore() }
            .task {
                await model.load(library: library, maxPixelSize: Metrics.Editor.Pixels.preview)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                if let delay = EditorDebugLaunch.closeAfter {
                    try? await Task.sleep(for: .seconds(delay))
                    close()
                }
                #endif
            }
            .confirmationDialog("Revert to Original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) {
                    model.revertToOriginal()
                    close()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All edits to this photo will be removed. The file on the drive was never changed.")
            }
            .alert("Couldn’t Save a Copy", isPresented: Binding(get: { saveCopyError != nil }, set: { if !$0 { saveCopyError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveCopyError ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .notEditable(let reason):
            EditorNotEditable(reason: reason, systemImage: "photo.badge.exclamationmark", close: close)
        case .loading, .ready:
            editor
        }
    }

    /// Opened from the Mac viewer: once the canvas is laid out in the window (its first layouts
    /// are at a provisional size, elsewhere), the photo has been drawn where the viewer had it;
    /// it then moves to its own place as the editor's sidebar slides in and the library's goes.
    private func settleHandoff(canvas: CGRect) {
        guard model.isAtHandoff, !isSettlingHandoff, let page = model.handoffFrame, canvas.intersects(page) else { return }
        isSettlingHandoff = true
        Task { @MainActor in
            withAnimation(.smooth) {
                model.isAtHandoff = false
                showsControls = true
                librarySidebar.hide()
            }
        }
    }

    /// The Mac's Revert to Original, once there is an edit to revert.
    private var revertToOriginal: (() -> Void)? {
        #if os(macOS)
        guard model.state == .ready, model.hasEdits else { return nil }
        return { withAnimation(.snappy) { model.clearEdits() } }
        #else
        nil
        #endif
    }

    /// Closes the editor. Opened from the Mac viewer, the photo first goes back to where the
    /// viewer shows it, and the library's sidebar comes back as it was, so the viewer takes over
    /// without a jump.
    private func close() {
        #if os(macOS)
        let movesBack = model.handoffFrame != nil && !model.isAtHandoff
        withAnimation(.smooth) {
            if movesBack {
                model.isAtHandoff = true
                showsControls = false
            }
            librarySidebar.restore()
        } completion: { onClose() }
        #else
        onClose()
        #endif
    }

    private func done() {
        model.commit()
        close()
    }

    /// Save as Copy is possible once there is an edit to save and the drive can be written to.
    private var canSaveCopy: Bool {
        model.state == .ready && model.recipe != EditRecipe() && !isSavingCopy
            && library.writeAccess(for: item.sourceID).isAllowed
    }

    /// Writes the edited photo next to the original as a new file, then closes without
    /// changing the original's own edit.
    private func saveCopy() {
        isSavingCopy = true
        let recipe = model.recipe
        Task {
            defer { isSavingCopy = false }
            do {
                try await library.saveEditedCopy(of: item, recipe: recipe)
                close()
            } catch {
                saveCopyError = error.localizedDescription
            }
        }
    }

    private var editor: some View {
        NavigationStack {
            EditorScaffold(isRegular: isRegular, showsColumn: $showsControls,
                           cropping: model.mode == .crop && !model.isDraggingCrop) {
                EditorCanvas(model: model, insets: EditorLayout.insets, cropInsets: EditorLayout.cropInsets)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { settleHandoff(canvas: $0) }
            } panel: {
                tools(axis: .horizontal)
            } column: {
                #if os(macOS)
                MacEditorSidebar(model: model)
                    .disabled(model.state != .ready)
                #else
                tools(axis: .vertical)
                #endif
            } bottom: {
                EmptyView()
            }
            .editorHoldToShowOriginal($model.showsOriginal)
            .background {
                EditorUndoShortcuts(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
            }
            .toolbar { toolbar }
            .navigationTitle(model.mode.title)
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            // On narrow screens the bar has no room for it, and the picker below names the tab.
            .toolbar(removing: isRegular ? nil : .title)
            .statusBarHidden(!isRegular)
            #endif
        }
    }

    /// The tab's controls, along the bottom (`.horizontal`) or in the column (`.vertical`).
    private func tools(axis: Axis) -> some View {
        Group {
            switch model.mode {
            case .adjust: AdjustToolDial(model: model, axis: axis)
            case .filters: FilterStrip(model: model, axis: axis)
            case .crop: CropStraightenControls(model: model, axis: axis)
            }
        }
        .disabled(model.state != .ready)
    }

    private var toolbar: some ToolbarContent {
        EditorToolbar(isRegular: isRegular, modes: EditorModel.Mode.allCases, mode: $model.mode, title: { $0.title },
                      hasChanges: model.hasChanges, canFinish: model.state == .ready, isSaving: isSavingCopy,
                      showsControls: $showsControls, revertToOriginal: revertToOriginal, close: close, done: done) {
            #if os(macOS)
            EditorMacTools(model: model)
            #else
            // Crop's rotate and flip take Undo / Redo's place (⌘Z still works).
            if model.mode == .crop {
                EditorCropTools(model: model)
            } else {
                EditorUndoButtons(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                    .disabled(model.state != .ready)
            }
            #endif
        } trailing: {
            // On the Mac the aspect ratios are in the sidebar.
            #if os(iOS)
            if model.mode == .crop {
                EditorAspectMenu(model: model)
            }
            #endif
        } more: {
            Button("Save as Copy", systemImage: "plus.square.on.square", action: saveCopy)
                .disabled(!canSaveCopy)
            #if os(iOS)
            if model.canRevert {
                Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                    confirmingRevert = true
                }
            }
            #endif
        }
    }
}

/// What shows when a photo or video can't be edited.
struct EditorNotEditable: View {
    let reason: String
    let systemImage: String
    let close: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Can’t Edit", systemImage: systemImage)
        } description: {
            Text(reason)
        } actions: {
            Button("Close", action: close)
                .buttonStyle(.glass)
                .keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EditorStyle.background.ignoresSafeArea())
    }
}

#if os(macOS)
import AppKit

/// Makes its window dark while it is in it, and gives the window back its own appearance
/// when it goes.
private struct EditorDarkWindow: NSViewRepresentable {
    final class Coordinator {
        weak var window: NSWindow?
        var previous: NSAppearance?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.window == nil else { return }
        // The view joins its window after this first update.
        Task { @MainActor in
            guard coordinator.window == nil, let window = view.window else { return }
            coordinator.window = window
            coordinator.previous = window.appearance
            window.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        guard let window = coordinator.window else { return }
        // After the update that removes the editor. SwiftUI's views don't follow the window back
        // to inheriting its appearance by themselves (they stay dark), so tell them it changed.
        let previous = coordinator.previous
        Task { @MainActor in
            window.appearance = previous
            func notify(_ view: NSView) {
                view.viewDidChangeEffectiveAppearance()
                view.subviews.forEach(notify)
            }
            window.contentView.map(notify)
        }
    }
}
#endif
