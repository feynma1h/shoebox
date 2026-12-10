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
    @State private var foldersHeight: CGFloat = 0
    @State private var lastTopCard: Int?

    var body: some View {
        let layout = CardLayout(grouping: grouping, width: width)
        let rows = (cards.count + layout.columns - 1) / layout.columns
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: layout.spacing) {
                    if !folders.isEmpty {
                        FolderTilesView(folders: folders, onOpen: onOpenFolder)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { foldersHeight = $0 }
                    }
                    ForEach(0..<rows, id: \.self) { row in
                        HStack(alignment: .top, spacing: layout.gutter) {
                            ForEach(row * layout.columns..<min(cards.count, (row + 1) * layout.columns), id: \.self) { index in
                                DateCardView(
                                    card: cards[index],
                                    item: items[cards[index].keyIndex],
                                    grouping: grouping,
                                    size: CGSize(width: layout.cardWidth, height: layout.cardHeight),
                                    pixelSize: ThumbnailTier.pixelSize(points: max(layout.cardWidth, layout.cardHeight), scale: displayScale)
                                ) { onOpen(cards[index]) }
                            }
                        }
                        .id(row)
                    }
                }
                .padding(.horizontal, layout.margin)
                .padding(.vertical, 16)
            }
            .defaultScrollAnchor(startsAtNewest ? .bottom : .top, for: .initialOffset)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y + $0.contentInsets.top + $0.containerSize.height / 2
            } action: { _, middle in
                let pitch = layout.rowHeight + layout.spacing
                let headerHeight = folders.isEmpty ? 0 : foldersHeight + layout.spacing
                let row = Int(max(0, middle - headerHeight - 16) / pitch)
                let top = min(cards.count - 1, row * layout.columns)
                guard top >= 0, top != lastTopCard else { return }
                lastTopCard = top
                onTopCard(top)
            }
            .onAppear {
                guard let initialCard, initialCard < cards.count else { return }
                proxy.scrollTo(initialCard / layout.columns, anchor: .top)
            }
        }
    }
}

/// Sizes of the cards, measured on Photos: on iPhone one full-width card per row with
/// 20-point margins, Years cards 4:3, Months cards 3:2 under their month; columns on
/// wider screens.
nonisolated struct CardLayout {
    let columns: Int
    /// Vertical gap between rows (from a card to the next row's month title in Months).
    let spacing: CGFloat
    /// Horizontal gap between columns.
    let gutter: CGFloat
    let margin: CGFloat
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    /// The month title above each Months card, with its gap to the card (0 in Years).
    let headerHeight: CGFloat

    static let monthTitleHeight: CGFloat = 30
    static let monthTitleGap: CGFloat = 10

    init(grouping: GridGrouping, width: CGFloat) {
        let isYears = grouping == .years
        margin = 20
        gutter = 20
        spacing = isYears ? 30 : 26
        // Narrowest a card may get before another column fits.
        let minimum: CGFloat = isYears ? 420 : 330
        columns = max(1, Int((width - 2 * margin + gutter) / (minimum + gutter)))
        cardWidth = max(1, (width - 2 * margin - CGFloat(columns - 1) * gutter) / CGFloat(columns))
        cardHeight = (cardWidth * (isYears ? 3.0 / 4.0 : 2.0 / 3.0)).rounded()
        headerHeight = isYears ? 0 : Self.monthTitleHeight + Self.monthTitleGap
    }

    /// Height of one row: the card and, in Months, its title.
    var rowHeight: CGFloat { headerHeight + cardHeight }
}

struct DateCardView: View {
    let card: DateCard
    let item: MediaItem
    let grouping: GridGrouping
    let size: CGSize
    let pixelSize: Int
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: CardLayout.monthTitleGap) {
            if grouping == .months {
                // Photos puts the month over the card, in the page's own colour.
                Text(card.title)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(height: CardLayout.monthTitleHeight, alignment: .bottomLeading)
            }
            Button(action: action) {
                Color.clear
                    .frame(width: size.width, height: size.height)
                    .overlay {
                        ThumbnailView(item: item, pixelSize: pixelSize)
                    }
                    .overlay(alignment: .topLeading) { label }
                    .clipShape(.rect(cornerRadius: 14))
                    .contentShape(.rect(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
            }
            .buttonStyle(CardButtonStyle())
        }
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
                    .font(.system(size: 24, weight: .bold))
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
            } else {
                Text(card.range.count, format: .number)
                    .font(.title3.weight(.medium))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(alignment: .top) {
            // Keeps white type readable over a light photo.
            LinearGradient(colors: [.black.opacity(0.22), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 80)
        }
    }
}

/// Shrinks a card a little while it is pressed.
private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}
