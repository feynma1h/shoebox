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
/// Cancel, as Photos' editor labels it: text in a glass capsule.
struct EditorCancelButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Cancel").lineLimit(1).fixedSize()
        }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
    }
}

/// Done: yellow with dark text while there are changes, a plain glass capsule otherwise.
struct EditorDoneButton: View {
    let hasChanges: Bool
    let action: () -> Void

    var body: some View {
        if hasChanges {
            Button(action: action) {
                Text("Done").fontWeight(.semibold).lineLimit(1).fixedSize()
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(.yellow)
            .foregroundStyle(.black)
        } else {
            Button(action: action) {
                Text("Done").fontWeight(.semibold).lineLimit(1).fixedSize()
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .foregroundStyle(.secondary)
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
