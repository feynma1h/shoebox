import SwiftUI

/// Full-screen, non-destructive editor in the manner of Photos' Edit: for photos
/// Adjust, Filters and Crop, for videos the trim. Done stores the recipe (see
/// `EditStore`); the file on the drive is never touched. Present it full screen;
/// `onClose` is called after Done, Cancel or Revert.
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
    @State private var confirmingDiscard = false
    @State private var confirmingRevert = false
    @State private var showsAspects = false
    @State private var isSavingCopy = false
    @State private var saveCopyError: String?

    init(item: MediaItem, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _model = State(initialValue: EditorModel(item: item))
    }

    #if os(macOS)
    private static let previewPixelSize = 2560
    #else
    private static let previewPixelSize = 2048
    #endif

    var body: some View {
        content
            .task {
                await model.load(library: library, maxPixelSize: Self.previewPixelSize)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                #endif
            }
            #if os(macOS)
            .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { onClose() }
                Button("Keep Editing", role: .cancel) {}
            }
            #endif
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
            notEditable(reason)
        case .loading, .ready:
            #if os(macOS)
            macLayout
            #else
            phoneLayout
            #endif
        }
    }

    private func cancel() {
        if model.hasChanges { confirmingDiscard = true } else { onClose() }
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

    private func notEditable(_ reason: String) -> some View {
        ZStack {
            EditorStyle.background.ignoresSafeArea()
            ContentUnavailableView {
                Label("Can’t Edit", systemImage: "photo.badge.exclamationmark")
            } description: {
                Text(reason)
            } actions: {
                Button("Close") { onClose() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    // MARK: iPhone and iPad

    #if os(iOS)
    private var phoneLayout: some View {
        NavigationStack {
            phoneContent
                .toolbar { toolbar }
                .navigationBarTitleDisplayMode(.inline)
        }
        .statusBarHidden(EditorLayout.hidesStatusBar)
    }

    private var phoneContent: some View {
        VStack(spacing: 0) {
            EditorCanvas(model: model, insets: EditorLayout.phoneInsets, cropInsets: EditorLayout.phoneCropInsets)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if model.mode == .crop {
                        EditorLayout.cropToolbar(CropToolbar(model: model, showsAspects: $showsAspects))
                    }
                }
            Group {
                switch model.mode {
                case .adjust: AdjustToolDial(model: model)
                case .filters: FilterStrip(model: model)
                case .crop: CropBottomControls(model: model, showsAspects: showsAspects)
                }
            }
            .padding(.bottom, EditorLayout.phoneRulerBottom)
            .frame(height: EditorLayout.phonePanelHeight, alignment: .bottom)
            .padding(.top, -EditorLayout.phonePanelOverlap)
            .disabled(model.state != .ready)
            modePicker
                .padding(.top, 8)
                .padding(.bottom, EditorLayout.phoneTabsBottom)
        }
        .background(EditorStyle.background.ignoresSafeArea())
        .statusBarHidden(EditorLayout.hidesStatusBar)
    }

    private var toolbar: some ToolbarContent {
        EditorToolbar(title: model.mode.title, hasChanges: model.hasChanges, canFinish: model.state == .ready, isSaving: isSavingCopy,
                      close: onClose, done: done) {
            Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo)
                .disabled(!model.canUndo || model.state != .ready)
                .keyboardShortcut("z", modifiers: .command)
            Button("Redo", systemImage: "arrow.uturn.forward", action: model.redo)
                .disabled(!model.canRedo || model.state != .ready)
                .keyboardShortcut("z", modifiers: [.command, .shift])
        } more: {
            Button("Save as Copy", systemImage: "plus.square.on.square", action: saveCopy)
                .disabled(!canSaveCopy)
            if model.canRevert {
                Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                    confirmingRevert = true
                }
            }
        }
    }

    private var modePicker: some View {
        EditorModeTabs(modes: EditorModel.Mode.allCases, selection: $model.mode,
                       title: { $0.title }, symbol: { $0.symbol })
    }
    #endif

    // MARK: Mac

    #if os(macOS)
    private var macLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                if model.canRevert {
                    Button("Revert to Original") { confirmingRevert = true }
                }
                EditorUndoControls(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                    .disabled(model.state != .ready)
                Spacer()
                Picker("Mode", selection: $model.mode.animation(.snappy)) {
                    ForEach(EditorModel.Mode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button("Save as Copy", action: saveCopy)
                    .disabled(!canSaveCopy)
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .disabled(model.state != .ready)
            }
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            HStack(spacing: 0) {
                EditorCanvas(model: model, insets: EditorLayout.macInsets, cropInsets: EditorLayout.macCropInsets)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EditorStyle.background)
                Divider()
                MacEditorSidebar(model: model)
                    .frame(width: 290)
                    .disabled(model.state != .ready)
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
    #endif
}

/// Room around the photo, shared by the photo and video editors. The canvas keeps its
/// size in every mode (the crop toolbar sits in the room Crop leaves above the photo),
/// so only the photo moves when the mode changes.
enum EditorLayout {
    /// Photos (iPhone) gives the picture the whole height from the top bar to 27 pt below
    /// the top of the panel, so the name pill lies over the bottom of a tall picture.
    static let phoneInsets = EdgeInsets()
    /// The crop toolbar's row, then space for the crop handles at the sides.
    static let phoneCropInsets = EdgeInsets(top: 72, leading: 28, bottom: 0, trailing: 28)
    /// Photos (iPhone): the tab capsule's bottom 30 pt above the screen's edge, reaching into
    /// the home indicator's room, and the ruler's ticks ending 24 pt above the capsule (the
    /// ruler's own 4 pt below them, plus 12). The panel holds the tab's controls, bottom
    /// first; Filters' name pill tops it, 172 pt above the capsule as in Photos.
    static let phoneTabsBottom: CGFloat = -4
    static let phoneRulerBottom: CGFloat = 12
    static let phonePanelHeight: CGFloat = 164
    /// How far the picture's area reaches under the top of the panel.
    static let phonePanelOverlap: CGFloat = 27
    static let macInsets = EdgeInsets(top: 20, leading: 20, bottom: 20, trailing: 20)
    static let macCropInsets = EdgeInsets(top: 36, leading: 36, bottom: 36, trailing: 36)

    #if os(iOS)
    /// Photos hides the status bar while editing on iPhone and keeps it on iPad, where
    /// it also names the tab in the middle of the top bar.
    static var hidesStatusBar: Bool { UIDevice.current.userInterfaceIdiom != .pad }
    static var showsTitle: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// The crop toolbar in its row above the photo, fading in and out with Crop.
    static func cropToolbar(_ toolbar: CropToolbar) -> some View {
        toolbar
            .frame(height: 32)
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .transition(.opacity)
    }
    #endif
}
