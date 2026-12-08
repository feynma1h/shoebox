import SwiftUI

/// Full-screen, non-destructive photo editor in the manner of Photos' Edit:
/// Adjust, Filters and Crop. Done stores the recipe (see `EditStore`); the
/// file on the drive is never touched. Present it full screen; `onClose` is
/// called after Done, Cancel or Revert.
struct EditorView: View {
    let item: MediaItem
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @State private var model: EditorModel
    @State private var confirmingDiscard = false
    @State private var confirmingRevert = false
    @State private var showsAspects = false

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
            Spacer()
            if model.canRevert {
                Button("Revert") { confirmingRevert = true }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .foregroundStyle(.red)
            }
            Spacer()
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
