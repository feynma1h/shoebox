import SwiftUI

/// The editors' mode switch on iPhone and iPad, as Photos draws it: one glass capsule of buttons,
/// each the mode's icon over its name. The chosen mode is drawn in the primary style with a small
/// yellow marker, the others in the secondary style. The current tool's and filter's names stay
/// with their controls, as in Photos.
///
/// - `.vertical` (iPad, beside the picture's leading edge): the buttons stacked, each as wide as
///   the widest and padded above and below with the system's default padding, the marker just
///   outside the chosen icon's leading edge, in the capsule's padding (`EditorMarkedIcon`), so it
///   takes no room, as in Photos.
/// - `.horizontal` (iPhone, the bottom bar): the buttons side by side at the default spacing, their
///   names on one baseline, the marker above the chosen icon.
///
/// Either way the capsule takes only the room its content needs. What each button says comes
/// from the caller (`title`).
struct EditorModePill<Mode: Hashable & Identifiable>: View {
    let axis: Axis
    let modes: [Mode]
    @Binding var mode: Mode
    let symbol: (Mode) -> String
    let title: (Mode) -> String

    private var metrics = EditorMetrics()

    init(axis: Axis, modes: [Mode], mode: Binding<Mode>, symbol: @escaping (Mode) -> String,
         title: @escaping (Mode) -> String) {
        self.axis = axis
        self.modes = modes
        _mode = mode
        self.symbol = symbol
        self.title = title
    }

    var body: some View {
        Group {
            switch axis {
            case .vertical:
                VStack(spacing: 0) { buttons }
                    .padding()
            case .horizontal:
                HStack(alignment: .lastTextBaseline) { buttons }
                    .padding(.horizontal)
                    .padding(.vertical, metrics.mark)
            }
        }
        .fixedSize()
        .glassEffect(.regular, in: .capsule)
    }

    private var buttons: some View {
        ForEach(modes) { item in
            let isChosen = item == mode
            Button {
                withAnimation(.snappy) { mode = item }
            } label: {
                label(for: item, isChosen: isChosen)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
    }

    @ViewBuilder
    private func label(for item: Mode, isChosen: Bool) -> some View {
        let icon = Image(systemName: symbol(item)).imageScale(.large)
        let name = Text(title(item)).font(.caption).lineLimit(1)
        switch axis {
        case .vertical:
            VStack {
                EditorMarkedIcon {
                    icon
                    if isChosen { marker("arrowtriangle.right.fill") }
                }
                name
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical)
        case .horizontal:
            VStack {
                VStack(spacing: 0) {
                    marker("arrowtriangle.down.fill").opacity(isChosen ? 1 : 0)
                    icon
                }
                name
            }
        }
    }

    private func marker(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .imageScale(.small)
            .font(.caption2)
            .foregroundStyle(.yellow)
            .accessibilityHidden(true)
    }
}

/// An icon (the first subview) with a marker (the second, if any) just outside its leading edge,
/// at the system's spacing between the two. Only the icon takes room: the marker draws into
/// whatever padding is around it, so a chosen button is no wider than the others.
private struct EditorMarkedIcon: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(.unspecified) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let icon = subviews.first else { return }
        icon.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: .unspecified)
        guard subviews.count > 1 else { return }
        let marker = subviews[1]
        let gap = marker.spacing.distance(to: icon.spacing, along: .horizontal)
        marker.place(at: CGPoint(x: bounds.minX - gap, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}
