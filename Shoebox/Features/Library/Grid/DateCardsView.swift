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
    /// The card at the top of the visible area changed (by scrolling).
    let onTopCard: (Int) -> Void
    let onScrollPhase: (Bool) -> Void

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
                        HStack(spacing: layout.spacing) {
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
                .padding(.vertical, layout.spacing)
            }
            .defaultScrollAnchor(startsAtNewest ? .bottom : .top, for: .initialOffset)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                let pitch = layout.cardHeight + layout.spacing
                let headerHeight = folders.isEmpty ? 0 : foldersHeight + layout.spacing
                let row = Int(max(0, offset - headerHeight - layout.spacing) / pitch)
                let top = min(cards.count - 1, row * layout.columns)
                guard top >= 0, top != lastTopCard else { return }
                lastTopCard = top
                onTopCard(top)
            }
            .onScrollPhaseChange { _, phase in onScrollPhase(phase.isScrolling) }
            .onAppear {
                guard let initialCard, initialCard < cards.count else { return }
                proxy.scrollTo(initialCard / layout.columns, anchor: .top)
            }
        }
    }
}

/// Sizes of the cards: full width on iPhone, in columns on wider screens, as in Photos.
nonisolated struct CardLayout {
    let columns: Int
    let spacing: CGFloat
    let margin: CGFloat
    let cardWidth: CGFloat
    let cardHeight: CGFloat

    init(grouping: GridGrouping, width: CGFloat) {
        let isYears = grouping == .years
        margin = width < 500 ? 16 : 20
        spacing = width < 500 ? 12 : 16
        // Narrowest a card may get before another column fits.
        let minimum: CGFloat = isYears ? 420 : 330
        columns = max(1, Int((width - 2 * margin + spacing) / (minimum + spacing)))
        cardWidth = max(1, (width - 2 * margin - CGFloat(columns - 1) * spacing) / CGFloat(columns))
        // Years: nearly square; months a little flatter.
        cardHeight = (cardWidth * (isYears ? 1.0 : 0.82)).rounded()
    }
}

struct DateCardView: View {
    let card: DateCard
    let item: MediaItem
    let grouping: GridGrouping
    let size: CGSize
    let pixelSize: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Color.clear
                .frame(width: size.width, height: size.height)
                .overlay {
                    ThumbnailView(item: item, pixelSize: pixelSize)
                }
                .overlay(alignment: .topLeading) {
                    Text(card.title)
                        .font(grouping == .years ? .system(size: 34, weight: .bold) : .system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 18)
                        .padding(.top, 16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(alignment: .top) {
                            // Keeps white type readable over a light photo.
                            LinearGradient(colors: [.black.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 110)
                        }
                }
                .clipShape(.rect(cornerRadius: 22))
                .contentShape(.rect(cornerRadius: 22))
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.title)
        .accessibilityValue("\(card.range.count) items")
        .accessibilityAddTraits(.isButton)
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
