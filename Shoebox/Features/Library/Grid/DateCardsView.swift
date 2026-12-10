import SwiftUI

/// The Years and Months views: a card per year or month, each with a key photo and its
/// date, as in Photos. Tapping a card opens the next finer view at that place.
struct DateCardsView: View {
    let grouping: GridGrouping
    let cards: [DateCard]
    let items: [MediaItem]
    let folders: [FolderNode]
    /// Width available to the content, measured by the parent.
    let width: CGFloat
    /// Open on the last card (the newest, for the Library in Oldest First).
    let startsAtNewest: Bool
    /// Card to open scrolled to (top), if any.
    let initialCard: Int?
    let onOpenFolder: (FolderNode) -> Void
    let onOpen: (DateCard) -> Void
    /// The card in the middle of the visible area changed (by scrolling): where a switch
    /// to another view opens.
    let onTopCard: (Int) -> Void

    @Environment(\.displayScale) private var displayScale
    /// Narrowest a card gets before another column fits.
    @ScaledMetric(relativeTo: .title) private var yearCardMinimum = Metrics.Library.Scaled.yearCardMinimum
    @ScaledMetric(relativeTo: .title2) private var monthCardMinimum = Metrics.Library.Scaled.monthCardMinimum
    @State private var lastTopCard: Int?

    var body: some View {
        let minimum = grouping == .years ? yearCardMinimum : monthCardMinimum
        // An adaptive column is narrower than two minimums, or a second column would fit.
        let pixelSize = ThumbnailTier.pixelSize(points: 2 * minimum, scale: displayScale)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !folders.isEmpty {
                        FolderTilesView(folders: folders, onOpen: onOpenFolder)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), alignment: .top)], alignment: .leading) {
                        ForEach(cards.indices, id: \.self) { index in
                            DateCardView(
                                card: cards[index],
                                item: items[cards[index].keyIndex],
                                grouping: grouping,
                                pixelSize: pixelSize
                            ) { onOpen(cards[index]) }
                            .id(index)
                        }
                    }
                    .scrollTargetLayout()
                    .scenePadding()
                }
            }
            .defaultScrollAnchor(startsAtNewest ? .bottom : .top, for: .initialOffset)
            .onScrollTargetVisibilityChange(idType: Int.self) { visible in
                // The card in the middle of what is on screen.
                let sorted = visible.sorted()
                guard !sorted.isEmpty else { return }
                let top = sorted[sorted.count / 2]
                guard top != lastTopCard else { return }
                lastTopCard = top
                onTopCard(top)
            }
            .onAppear {
                guard let initialCard, initialCard < cards.count else { return }
                proxy.scrollTo(initialCard, anchor: .top)
            }
        }
    }
}

struct DateCardView: View {
    let card: DateCard
    let item: MediaItem
    let grouping: GridGrouping
    let pixelSize: Int
    let action: () -> Void
    @ScaledMetric(relativeTo: .title2) private var corner = Metrics.Library.Scaled.cardCorner

    private var shape: ConcentricRectangle {
        ConcentricRectangle(corners: .concentric(minimum: .fixed(corner)), isUniform: true)
    }

    var body: some View {
        VStack(alignment: .leading) {
            if grouping == .months {
                // Photos puts the month over the card, in the page's own colour.
                Text(card.title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Button(action: action) {
                Color.clear
                    .aspectRatio(grouping == .years ? Metrics.Library.Math.yearCardAspect : Metrics.Library.Math.monthCardAspect,
                                 contentMode: .fit)
                    .overlay {
                        ThumbnailView(item: item, pixelSize: pixelSize)
                    }
                    .overlay(alignment: .topLeading) { label }
                    .clipShape(shape)
                    .contentShape(shape)
            }
            .buttonStyle(.plain)
        }
        // Clear of the next row's month title.
        .padding(.bottom)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.title)
        .accessibilityValue("\(card.range.count) items")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    /// Years: the year on the card. Months: how many items the month holds.
    private var label: some View {
        Group {
            if grouping == .years {
                Text(card.title)
                    .font(.title.bold())
            } else {
                Text(card.range.count, format: .number)
                    .font(.title3.weight(.medium))
                    .monospacedDigit()
            }
        }
        .padding()
        .foregroundStyle(.white)
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // Keeps white type readable over a light photo: the top half darkens a little.
            Rectangle()
                .fill(.black.tertiary)
                .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .center))
        }
    }
}
