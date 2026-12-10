import SwiftUI

/// Non-destructive editor in the manner of Photos' Edit: for photos Adjust, Filters and
/// Crop, for videos also the trim. Done stores the recipe (see `EditStore`); the file on the
/// drive is never touched. Present it full screen on iPhone and iPad; on the Mac it takes the
/// viewer's place in the window, as Photos for Mac's editor does. `onClose` is called after
/// Done, Cancel or (on iPhone and iPad) Revert.
struct EditorView: View {
    let item: MediaItem
    let onClose: () -> Void

    var body: some View {
        switch item.kind {
        case .photo: PhotoEditorView(item: item, onClose: onClose)
        case .video: VideoEditorView(item: item, onClose: onClose)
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
    /// The controls' column beside the picture (wide windows; the top bar hides it).
    @State private var showsControls = true
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isRegular: Bool { sizeClass == .regular }
    #else
    private var isRegular: Bool { true }
    #endif

    init(item: MediaItem, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _model = State(initialValue: EditorModel(item: item))
    }

    var body: some View {
        content
            .task {
                await model.load(library: library, maxPixelSize: Metrics.Editor.Pixels.preview)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                #endif
            }
            .confirmationDialog("Revert to Original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) {
                    model.revertToOriginal()
                    onClose()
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
            EditorNotEditable(reason: reason, systemImage: "photo.badge.exclamationmark", close: onClose)
        case .loading, .ready:
            editor
        }
    }

    private func done() {
        model.commit()
        onClose()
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
                onClose()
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
                      showsControls: $showsControls, close: onClose, done: done) {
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
            #if os(macOS)
            // The aspect ratios are in the sidebar.
            EditorRevertButton(model: model)
            #else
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
