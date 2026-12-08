import SwiftUI

/// Colours of the editors, which follow the system appearance as Photos' editor does:
/// a white page with dark controls in light mode, black with light controls in dark.
enum EditorStyle {
    /// Around the photo or video.
    static var background: Color {
        #if os(macOS)
        Color(nsColor: .underPageBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    /// Text, icons and tick marks drawn on `background`.
    static func ink(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .white : .black
    }

    /// The video editor's trim bar (Photos' grey rounded bar behind the frames).
    static func trimBar(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.42) : Color(white: 0.72)
    }
}

#if os(iOS)
/// The editors' top bar on iPhone and iPad, as Photos has it: ✕, then the tools of the
/// tab (Undo / Redo, or mute in the Video tab) in one capsule; on the right •••, then ✓.
/// They are real toolbar items, so they get the system's glass buttons (all the same
/// size) and the discard pop-up grows out of the ✕ as it does in Photos.
struct EditorToolbar<Tools: View, More: View>: ToolbarContent {
    /// The tab's name, shown in the middle of the bar on iPad (as Photos does there).
    let title: String
    let hasChanges: Bool
    let canFinish: Bool
    let isSaving: Bool
    let close: () -> Void
    let done: () -> Void
    @ViewBuilder let tools: Tools
    @ViewBuilder let more: More

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            EditorCancelButton(hasChanges: hasChanges, close: close)
        }
        ToolbarSpacer(.fixed, placement: .topBarLeading)
        ToolbarItemGroup(placement: .topBarLeading) {
            tools
        }
        if EditorLayout.showsTitle {
            ToolbarItem(placement: .principal) {
                Text(title.uppercased())
                    .font(.subheadline.weight(.medium))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                more
            } label: {
                Label("More", systemImage: isSaving ? "hourglass" : "ellipsis")
            }
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            EditorDoneButton(hasChanges: hasChanges, action: done)
                .disabled(!canFinish)
        }
    }
}

/// ✕: closes the editor, first asking in a pop-up that grows out of the button (as
/// Photos does) when there are changes to lose.
struct EditorCancelButton: View {
    let hasChanges: Bool
    let close: () -> Void

    @State private var confirmingDiscard = false

    var body: some View {
        Button("Cancel", systemImage: "xmark") {
            if hasChanges { confirmingDiscard = true } else { close() }
        }
        .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .hidden) {
            Button("Discard Changes", role: .destructive, action: close)
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Are you sure you want to discard your changes?")
        }
    }
}

/// ✓: yellow with a dark tick while there are changes, a plain glass circle with a grey
/// tick otherwise (as in Photos).
struct EditorDoneButton: View {
    let hasChanges: Bool
    let action: () -> Void

    var body: some View {
        if hasChanges {
            Button("Done", systemImage: "checkmark", action: action)
                .buttonStyle(.glassProminent)
                .tint(.yellow)
                .foregroundStyle(.black)
        } else {
            // A toolbar draws its buttons' labels in the tint; the tick is grey as in Photos.
            Button(action: action) {
                Label("Done", systemImage: "checkmark")
            }
            .tint(.secondary)
        }
    }
}

/// The mode tabs in a glass capsule: the selected one's label in the primary colour
/// with a small yellow triangle above it, the others grey (as in Photos).
struct EditorModeTabs<Mode: Hashable & Identifiable>: View {
    let modes: [Mode]
    @Binding var selection: Mode
    let title: (Mode) -> String
    let symbol: (Mode) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(modes) { mode in
                let selected = selection == mode
                Button {
                    withAnimation(.snappy) { selection = mode }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.yellow)
                            .opacity(selected ? 1 : 0)
                        Image(systemName: symbol(mode))
                            .font(.system(size: 19, weight: .medium))
                            .frame(height: 24)
                        Text(title(mode))
                            .font(.caption.weight(selected ? .semibold : .regular))
                    }
                    .frame(width: 72, height: 58)
                    .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .glassEffect(.regular, in: Capsule())
    }
}
#endif
