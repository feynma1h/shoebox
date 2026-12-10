import SwiftUI

/// Non-destructive editor in the manner of Photos' Edit: for photos Adjust, Filters and
/// Crop, for videos also the trim. Done stores the recipe (see `EditStore`); the file on the
/// drive is never touched. Present it full screen on iPhone and iPad; on the Mac it takes the
/// viewer's place in the window, as Photos for Mac's editor does. `onClose` is called after
/// Done, Cancel (Esc on the Mac) or (on iPhone and iPad) Revert.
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
        // `RootView` makes the window dark and takes away its sidebar button.
        .preference(key: MacEditorIsOpen.self, value: true)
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
/// then given back as it was (one the reader had hidden stays hidden).
///
/// Both happen at once, never animated: in the frame the editor takes the viewer's place (when
/// the window also turns dark), and in the frame the viewer takes it back. The split view runs
/// its own animation for a column, on AppKit's timing, and collapsing it was the costliest work
/// in the opening (about 130 ms in one frame, then the sidebar's list laid out again at every
/// width); inside the photo's move it made the move stutter. The photo is placed in window
/// coordinates, so it doesn't move when the column goes or comes back.
struct EditorLibrarySidebar: DynamicProperty {
    @Environment(\.librarySidebar) private var sidebar
    @State private var before: NavigationSplitViewVisibility?

    func hide() {
        #if os(macOS)
        guard let sidebar, before == nil else { return }
        before = sidebar.wrappedValue
        withTransaction(Self.immediate) { sidebar.wrappedValue = .detailOnly }
        #endif
    }

    func restore() {
        #if os(macOS)
        guard let sidebar, let before else { return }
        withTransaction(Self.immediate) { sidebar.wrappedValue = before }
        self.before = nil
        #endif
    }

    /// No animation, whatever animation the caller is in.
    private static var immediate: Transaction {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        return transaction
    }
}

/// True while the Mac editor is open in the window. `RootView` then gives the window Photos for
/// Mac's dark appearance, whatever the system's, and takes away the window's sidebar button (it
/// would bring back the library's sidebar the editor hides).
struct MacEditorIsOpen: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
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
    /// Where the Mac's photo bar has its items (`EditorPhotoBar`).
    @State private var photoBar = EditorPhotoBar()
    @State private var saveCopyError: String?
    /// The Mac's panel beside the picture (`EditorPanelSlot`). Opened from the Mac viewer it
    /// slides in as the photo moves to its place; otherwise it shows from the start (on iPad the
    /// column always shows).
    @Environment(\.editorPanelSlot) private var panelSlot
    @State private var isSettlingHandoff = false
    /// Opened from the Mac viewer, the full-size picture is decoded once the photo has moved to its
    /// place, so the move has the main thread to itself.
    @State private var isMoving: Bool
    /// The Mac's Info card (`showInfo`), the viewer's own.
    @State private var info = ViewerModel()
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
        _isMoving = State(initialValue: handoffFrame != nil)
    }

    var body: some View {
        content
            .onAppear {
                librarySidebar.hide()
                #if os(macOS)
                // Opened from the viewer, the panel slides in with the photo's move instead.
                if model.handoffFrame == nil { panelSlot?.isPresented = true }
                #endif
            }
            .onDisappear { librarySidebar.restore() }
            .task(id: isMoving) {
                guard !isMoving else { return }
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
    /// it then moves to its own place as the editor's sidebar slides in. (The library's sidebar
    /// has already gone, in the editor's first frame; see `EditorLibrarySidebar`.)
    private func settleHandoff(canvas: CGRect) {
        guard model.isAtHandoff, !isSettlingHandoff, let page = model.handoffFrame, canvas.intersects(page) else { return }
        isSettlingHandoff = true
        Task { @MainActor in
            withAnimation(.smooth) {
                model.isAtHandoff = false
                panelSlot?.isPresented = true
            } completion: {
                isMoving = false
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
    /// viewer shows it; then the library's sidebar comes back as it was, in the frame the viewer
    /// takes over, so nothing jumps.
    private func close() {
        #if os(macOS)
        let movesBack = model.handoffFrame != nil && !model.isAtHandoff
        withAnimation(.smooth) {
            if movesBack {
                model.isAtHandoff = true
                panelSlot?.isPresented = false
            }
        } completion: {
            librarySidebar.restore()
            onClose()
        }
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
            EditorScaffold(isRegular: isRegular, minPictureWidth: photoBar.minWidth,
                           cropping: model.mode == .crop && !model.isDraggingCrop) {
                EditorCanvas(model: model, insets: EditorLayout.insets, cropInsets: EditorLayout.cropInsets)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { settleHandoff(canvas: $0) }
                    #if os(macOS)
                    .editorInfoCard(item: item, model: info)
                    #endif
            } panel: {
                tools(axis: .horizontal)
            } column: {
                tools(axis: .vertical)
            } bottom: {
                EmptyView()
            } modes: {
                EditorModePill(axis: .vertical, modes: EditorModel.Mode.allCases, mode: $model.mode, symbol: \.symbol, title: \.title)
                    .disabled(model.state != .ready)
            }
            .editorHoldToShowOriginal($model.showsOriginal)
            .background {
                EditorUndoShortcuts(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                #if os(macOS)
                EditorCancelShortcut(hasChanges: model.hasChanges, close: close)
                #endif
            }
            .toolbar { toolbar(.photo) }
            .focusedSceneValue(\.editorSaveCopy, canSaveCopy ? EditorSaveCopyAction(item: item.id, perform: saveCopy) : nil)
            .navigationTitle(model.mode.title)
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            // On narrow screens the bar has no room for it, and the picker below names the tab.
            .toolbar(removing: isRegular ? nil : .title)
            .statusBarHidden(!isRegular)
            #endif
        }
        #if os(macOS)
        .editorPanel(refresh: isSavingCopy) {
            MacEditorSidebar(model: model)
                .disabled(model.state != .ready)
                .toolbar { toolbar(.panel) }
        }
        #endif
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

    private func toolbar(_ part: EditorToolbarPart) -> some ToolbarContent {
        EditorToolbar(isRegular: isRegular, modes: EditorModel.Mode.allCases, mode: $model.mode, title: { $0.title }, symbol: { $0.symbol },
                      hasChanges: model.hasChanges, canFinish: model.state == .ready, isSaving: isSavingCopy,
                      showsInfo: $info.showInfo, revertToOriginal: revertToOriginal, part: part, photoBar: $photoBar, close: close, done: done) {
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

extension View {
    /// The Mac editor's Info: the viewer's Info card, in the top-trailing corner over the picture
    /// (the picture stays where it is), shown by the toolbar's Info button.
    func editorInfoCard(item: MediaItem, model: ViewerModel) -> some View {
        modifier(EditorInfoCard(item: item, model: model))
    }
}

private struct EditorInfoCard: ViewModifier {
    let item: MediaItem
    let model: ViewerModel
    @ScaledMetric(relativeTo: .body) private var width = Metrics.Viewer.Scaled.infoCardWidth

    func body(content: Content) -> some View {
        content.overlay {
            if model.showInfo {
                GeometryReader { proxy in
                    InfoPanelView(item: item, style: .card(maxHeight: proxy.size.height))
                        .frame(width: min(width, proxy.size.width))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
                .environment(model)
                .transition(.opacity)
            }
        }
    }
}

/// The open editor's Save as Copy, for the menu bar; nil when there is nothing to save (no edit,
/// a drive that can't be written to, a copy already being saved).
///
/// Equal for the same item: each redraw makes a new closure, and a focused value that never
/// compares equal makes the window's toolbar take its items again on every pass. With the Mac
/// editor's panel in the window's split view that never settled, and AppKit gave up.
struct EditorSaveCopyAction: Equatable {
    let item: MediaItem.ID
    let perform: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.item == rhs.item }
}

extension FocusedValues {
    @Entry var editorSaveCopy: EditorSaveCopyAction?
}

/// File ▸ Save as Copy (⇧⌘S), the editors' ••• item, so it can be reached from the keyboard.
struct EditorCommands: Commands {
    @FocusedValue(\.editorSaveCopy) private var saveCopy

    var body: some Commands {
        CommandGroup(after: .saveItem) {
            Button("Save as Copy") { saveCopy?.perform() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(saveCopy == nil)
        }
    }
}
