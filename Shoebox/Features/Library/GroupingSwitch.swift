import SwiftUI

/// Lays its children side by side, each as wide as the widest, so a segment keeps its width
/// whichever one is selected. Heights follow the tallest child, or what the parent offers.
struct EqualWidthHStack: Layout {
    /// The width every segment gets: the widest of the labels' own widths.
    static func segmentWidth(_ widths: [CGFloat]) -> CGFloat { widths.max() ?? 0 }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)) }
        let width = Self.segmentWidth(sizes.map(\.width))
        return CGSize(width: width * CGFloat(subviews.count), height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let width = bounds.width / CGFloat(subviews.count)
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX + width * CGFloat(index), y: bounds.minY),
                          proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

#if os(iOS)
/// Photos' Years / Months / All on iPhone and iPad. The system segmented control gives each
/// segment only its label plus a fixed margin, and no option widens it; Photos' segments are
/// roomier. Each segment here is a button whose label gets the system's default padding, all as
/// wide as the widest; a highlighted capsule slides behind the chosen one. It sits on the bar's own glass,
/// which is its track: the bar sets the track's height and the inset around the pill.
/// VoiceOver, Voice Control and adjust gestures see the system segmented picker it stands for.
struct GroupingSwitch: View {
    @Binding var selection: GridGrouping
    let title: (GridGrouping) -> LocalizedStringKey

    @Namespace private var namespace
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        EqualWidthHStack {
            ForEach(GridGrouping.allCases) { option in
                segment(option)
            }
        }
        .accessibilityRepresentation {
            Picker("Group By", selection: $selection) {
                ForEach(GridGrouping.allCases) { Text(title($0)).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }

    private func segment(_ option: GridGrouping) -> some View {
        Button {
            withAnimation(.snappy) { selection = option }
        } label: {
            Text(title(option))
                // The system segmented control's text style, which Photos' labels share.
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isEnabled ? .primary : .tertiary)
        .background {
            if option == selection {
                // The system segmented control's highlight: a fill on the bar's glass. (A glass
                // pill here covered its own label.)
                Capsule()
                    .fill(.fill.secondary)
                    .matchedGeometryEffect(id: "selection", in: namespace)
            }
        }
    }
}
#endif
