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
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .task {
                await model.load(library: library, maxPixelSize: Self.previewPixelSize)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                #endif
            }
            .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { onClose() }
                Button("Keep Editing", role: .cancel) {}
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
            Color.black.ignoresSafeArea()
            ContentUnavailableView {
                Label("Can’t Edit", systemImage: "photo.badge.exclamationmark")
            } description: {
                Text(reason)
            } actions: {
                Button("Close") { onClose() }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
            }
            .foregroundStyle(.white)
        }
    }

    // MARK: iPhone and iPad

    #if os(iOS)
    private var phoneLayout: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 16)
                .padding(.top, 4)
            if model.mode == .crop {
                CropToolbar(model: model, showsAspects: $showsAspects)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
            }
            EditorCanvas(model: model)
                .padding(.horizontal, model.mode == .crop ? 28 : 0)
                .padding(.vertical, model.mode == .crop ? 24 : 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Group {
                switch model.mode {
                case .adjust: AdjustToolDial(model: model)
                case .filters: FilterStrip(model: model)
                case .crop: CropBottomControls(model: model, showsAspects: showsAspects)
                }
            }
            .frame(height: 140)
            .disabled(model.state != .ready)
            modePicker
                .padding(.top, 8)
                .padding(.bottom, 6)
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button("Cancel", systemImage: "xmark", action: cancel)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            EditorUndoControls(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                .disabled(model.state != .ready)
            Spacer()
            Menu {
                Button("Save as Copy", systemImage: "plus.square.on.square", action: saveCopy)
                    .disabled(!canSaveCopy)
                if model.canRevert {
                    Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                        confirmingRevert = true
                    }
                }
            } label: {
                Image(systemName: isSavingCopy ? "hourglass" : "ellipsis")
                    .frame(width: 22, height: 22)
            }
            .accessibilityLabel("More")
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            Button("Done", systemImage: "checkmark", action: done)
                .labelStyle(.iconOnly)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .tint(model.hasChanges ? .yellow : .gray)
                .disabled(model.state != .ready)
        }
    }

    private var modePicker: some View {
        HStack(spacing: 4) {
            ForEach(EditorModel.Mode.allCases) { mode in
                let selected = model.mode == mode
                Button {
                    withAnimation(.snappy) { model.mode = mode }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: mode.symbol)
                            .font(.system(size: 17, weight: .medium))
                        Text(mode.title)
                            .font(.caption2.weight(.semibold))
                    }
                    .frame(width: 76, height: 46)
                    .foregroundStyle(selected ? .yellow : .white.opacity(0.8))
                    .background(selected ? Color.white.opacity(0.14) : .clear, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .glassEffect(.regular, in: Capsule())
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
                Picker("Mode", selection: $model.mode) {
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
                EditorCanvas(model: model)
                    .padding(model.mode == .crop ? 36 : 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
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
