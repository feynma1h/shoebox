import SwiftUI

/// Buttons the presenter adds to the viewer's chrome, laid out as in Photos: one button at
/// the bottom left, extra buttons in the bottom centre group (after Info), one button at
/// the bottom right, and a ⋯ menu at the top right. (In landscape on iPhone, and on iPad,
/// they all move into the top bar.) Every slot is empty by default, and an empty slot
/// draws nothing.
struct ViewerActions {
    var leading: ViewerAction?
    var center: [ViewerAction] = []
    var trailing: ViewerAction?
    var menu: [ViewerAction] = []

    init(leading: ViewerAction? = nil, center: [ViewerAction] = [], trailing: ViewerAction? = nil,
         menu: [ViewerAction] = []) {
        self.leading = leading
        self.center = center
        self.trailing = trailing
        self.menu = menu
    }
}

/// One button in a `ViewerActions` slot, acting on the item on screen.
struct ViewerAction: Identifiable {
    let id: String
    var title: String
    var systemImage: String
    var role: ButtonRole?
    var isEnabled: (MediaItem) -> Bool = { _ in true }
    var perform: (MediaItem) -> Void
    /// The action deletes the item: the button asks first, in a confirmation that the
    /// system grows out of the toolbar button, and `perform` is not used.
    var confirmsDeletion = false
    /// Mac: the button shows its title as text rather than its symbol, as the main action in the
    /// system's prominent style (Edit, as in Photos).
    var showsTitleOnly = false

    init(id: String, title: String, systemImage: String, role: ButtonRole? = nil,
         isEnabled: @escaping (MediaItem) -> Bool = { _ in true }, perform: @escaping (MediaItem) -> Void) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.isEnabled = isEnabled
        self.perform = perform
    }
}

/// One line of the ⋯ menu as it looks for the item on screen: everything that decides
/// whether an open menu needs redrawing, and nothing else.
struct ViewerMenuEntry: Equatable, Identifiable {
    var id: String
    var title: String
    var systemImage: String
    var isDestructive: Bool
    var isEnabled: Bool

    static func entries(for actions: [ViewerAction], item: MediaItem?) -> [ViewerMenuEntry] {
        guard let item else { return [] }
        return actions.map { action in
            ViewerMenuEntry(id: action.id, title: action.title, systemImage: action.systemImage,
                            isDestructive: action.role == .destructive, isEnabled: action.isEnabled(item))
        }
    }
}

/// The viewer's bars: system toolbars with the system's glass buttons.
///
/// iOS: the top bar holds the back button, the date and time, and the ⋯ menu; on a
/// portrait iPhone a bottom bar holds the presenter's leading action, a group of Info and
/// the centre actions, and the trailing action. In landscape on iPhone, and on iPad, every
/// action moves into the top bar and there is no bottom bar.
///
/// Mac: the window toolbar, replacing the browser's title, search field and grid controls
/// while the viewer is open.
struct ViewerToolbar: ToolbarContent {
    let model: ViewerModel
    var actions = ViewerActions()
    /// iOS: every action in the top bar (landscape iPhone, iPad).
    var actionsOnTop = false
    let onClose: () -> Void

    /// The back button leads the top bar. (`.navigation` would put it after the other
    /// top-bar items on iPad.)
    private static var backPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }

    var body: some ToolbarContent {
        ToolbarItem(placement: Self.backPlacement) {
            Button("Back", systemImage: "chevron.backward", action: onClose)
                #if os(macOS)
                .help("Back to the grid (Esc)")
                #endif
        }

        ToolbarItem(placement: .principal) {
            if let item = model.currentItem {
                ViewerTitle(date: item.date)
                    .padding(.horizontal)
            }
        }
        #if os(macOS)
        .sharedBackgroundVisibility(.hidden)
        #endif

        #if os(iOS)
        if actionsOnTop {
            if let leading = actions.leading {
                ToolbarItem(placement: .topBarLeading) { ViewerActionButton(action: leading, model: model) }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                ViewerActionButtons(actions: actions.center, model: model)
                ViewerInfoButton(model: model)
                if let trailing = actions.trailing { ViewerActionButton(action: trailing, model: model) }
                ViewerMenuButton(model: model, actions: actions)
                    .equatable()
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                ViewerMenuButton(model: model, actions: actions)
                    .equatable()
            }
            if let leading = actions.leading {
                ToolbarItem(placement: .bottomBar) { ViewerActionButton(action: leading, model: model) }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItemGroup(placement: .bottomBar) {
                ViewerInfoButton(model: model)
                ViewerActionButtons(actions: actions.center, model: model)
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            if let trailing = actions.trailing {
                ToolbarItem(placement: .bottomBar) { ViewerActionButton(action: trailing, model: model) }
            }
        }
        #else
        ToolbarItem(placement: .primaryAction) {
            ViewerInfoButton(model: model)
                .help("Info (⌘I)")
        }
        // As in Photos for Mac: Share and Edit beside Info. Delete is ⌫ and the Image menu.
        if let item = model.currentItem {
            ToolbarItem(placement: .primaryAction) {
                ShareButton(item: item)
                    .help("Share")
            }
            ToolbarItem(placement: .primaryAction) {
                ViewerActionButtons(actions: actions.center, model: model)
            }
            // Edit draws its own prominent glass.
            .sharedBackgroundVisibility(.hidden)
        }
        #endif
    }
}

/// Shows or hides the info.
private struct ViewerInfoButton: View {
    let model: ViewerModel

    var body: some View {
        Button("Info", systemImage: model.showInfo ? "info.circle.fill" : "info.circle") {
            withAnimation { model.showInfo.toggle() }
        }
        .contentTransition(.symbolEffect(.replace))
        .accessibilityValue(model.showInfo ? "Shown" : "Hidden")
    }
}

/// A run of presenter actions, each its own toolbar button.
private struct ViewerActionButtons: View {
    let actions: [ViewerAction]
    let model: ViewerModel

    var body: some View {
        ForEach(actions) { action in
            ViewerActionButton(action: action, model: model)
        }
    }
}

/// One presenter action as a toolbar button, acting on the item on screen. A delete asks
/// first, in a confirmation the system grows out of the button.
private struct ViewerActionButton: View {
    let action: ViewerAction
    let model: ViewerModel

    @Environment(\.mediaActions) private var mediaActions
    @State private var pendingDeletion: MediaItem?

    var body: some View {
        if let item = model.currentItem {
            Button(role: action.role) {
                if action.confirmsDeletion {
                    pendingDeletion = item
                } else {
                    action.perform(item)
                }
            } label: {
                #if os(macOS)
                if action.showsTitleOnly {
                    Text(action.title)
                } else {
                    Label(action.title, systemImage: action.systemImage)
                }
                #else
                Label(action.title, systemImage: action.systemImage)
                #endif
            }
            .disabled(!action.isEnabled(item))
            #if os(macOS)
            .help(action.title)
            .viewerMainAction(action.showsTitleOnly)
            #endif
            .deleteConfirmation(item: $pendingDeletion) { mediaActions?.delete($0) }
        }
    }
}

/// The ⋯ menu of the presenter's extra actions.
///
/// The viewer redraws often (a scan bumping the library, the full-size photo arriving,
/// Live Text, playback, paging), and each redraw hands the chrome a new `ViewerActions`
/// of new closures. Rebuilding an open menu's content makes UIKit rebuild the menu,
/// which flickers. So this button sees only what the menu shows (`ViewerMenuEntry`
/// values) and redraws only when that changes; the action runs on whatever item is on
/// screen when it is chosen.
private struct ViewerMenuButton: View, Equatable {
    let entries: [ViewerMenuEntry]
    let perform: (_ actionID: String) -> Void

    init(model: ViewerModel, actions: ViewerActions) {
        entries = ViewerMenuEntry.entries(for: actions.menu, item: model.currentItem)
        perform = { [model] id in
            guard let item = model.currentItem, let action = actions.menu.first(where: { $0.id == id }),
                  action.isEnabled(item) else { return }
            action.perform(item)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries == rhs.entries
    }

    var body: some View {
        if !entries.isEmpty {
            Menu("More", systemImage: "ellipsis") {
                ForEach(entries) { entry in
                    Button(entry.title, systemImage: entry.systemImage, role: entry.isDestructive ? .destructive : nil) {
                        perform(entry.id)
                    }
                    .disabled(!entry.isEnabled)
                }
            }
        }
    }
}

/// The two lines above the media, as in Photos: when it was taken ("Today", "Wednesday",
/// "30 October", "5 March 2023") over the time of day. The file name is in the info.
struct ViewerTitle: View {
    let date: Date

    var body: some View {
        // Re-evaluated at least once a minute, so "Today" turns into "Yesterday" at midnight.
        TimelineView(.everyMinute) { context in
            VStack(spacing: 0) {
                Text(ViewerFormat.titleDate(date, relativeTo: context.date))
                    .font(.subheadline.weight(.semibold))
                Text(ViewerFormat.titleTime(date))
                    .font(.caption)
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

#if os(iOS)
/// The video controls and the filmstrip, floating over the media at the bottom of the safe
/// area (just above the bottom bar, when there is one), with the system's spacing around
/// them.
struct ViewerFloatingControls: View {
    let model: ViewerModel

    private var videoPlayback: VideoPlayback? {
        guard model.currentItem?.kind == .video, let playback = model.playback, !playback.failed else { return nil }
        return playback
    }

    /// Swiping the viewer down takes the filmstrip away first on an iPhone; on an iPad it
    /// goes with the rest of the controls.
    private static var filmstripFadesWithBars: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    var body: some View {
        VStack {
            if let playback = videoPlayback {
                VideoTransportControls(playback: playback, onToggleMute: { model.toggleMuted() })
                    .padding(.horizontal)
                    .dismissFade(.bars, model.dismissal)
            }
            FilmstripView(model: model)
                .dismissFade(.filmstrip(fadesWithBars: Self.filmstripFadesWithBars), model.dismissal)
        }
        .padding(.vertical)
        // They grow with the text size as far as the system's toolbars do, so at the
        // accessibility sizes they do not cover the media.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}
#endif


#if os(iOS)
/// The video controls: a glass play / pause button, the position on a system slider
/// between the elapsed and remaining times, and a glass mute button. Deliberately the
/// app's own controls: no AirPlay route picker, Picture in Picture or sharing can appear
/// here.
struct VideoTransportControls: View {
    let playback: VideoPlayback
    let onToggleMute: () -> Void

    var body: some View {
        GlassEffectContainer {
            HStack {
                Button {
                    playback.toggle()
                } label: {
                    Label {
                        Text(playback.isPlaying ? "Pause" : "Play")
                    } icon: {
                        StableSymbol(shown: playback.isPlaying ? "pause.fill" : "play.fill",
                                     options: ["play.fill", "pause.fill"])
                    }
                }
                .contentTransition(.symbolEffect(.replace))
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)

                HStack {
                    timeLabel(playback.currentTime.rounded(.down))
                    Slider(
                        value: Binding(get: { playback.currentTime }, set: { playback.seek(to: $0) }),
                        in: 0...max(playback.duration, 1),
                        onEditingChanged: { playback.setScrubbing($0) }
                    )
                    .accessibilityLabel("Playback position")
                    .accessibilityValue("\(ViewerFormat.duration(playback.currentTime)) of \(ViewerFormat.duration(playback.duration))")
                    timeLabel(max(playback.duration - playback.currentTime, 0).rounded(.up), prefix: "-")
                }
                .padding(.horizontal)
                // As tall as the buttons beside it.
                .frame(maxHeight: .infinity)
                .glassEffect(.regular, in: .capsule)

                Button {
                    onToggleMute()
                } label: {
                    Label {
                        Text(muteTitle)
                    } icon: {
                        StableSymbol(shown: playback.isMuted || playback.hasNoSound ? "speaker.slash.fill" : "speaker.wave.2.fill",
                                     options: ["speaker.wave.2.fill", "speaker.slash.fill"])
                    }
                }
                // Swaps at once, as in Photos. The glass button cross-fades a label that
                // changes, below any transaction, so each state is its own button: the old one
                // goes and the new one comes, with no animation.
                .id(playback.isMuted || playback.hasNoSound)
                .transaction { $0.animation = nil }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(playback.hasNoSound)
            }
            .labelStyle(.iconOnly)
            .fixedSize(horizontal: false, vertical: true)
        }
        .controlSize(.large)
    }

    private var muteTitle: String {
        playback.hasNoSound ? String(localized: "Sound Removed")
            : playback.isMuted ? String(localized: "Unmute") : String(localized: "Mute")
    }

    private func timeLabel(_ seconds: Double, prefix: String = "") -> some View {
        Text(prefix + ViewerFormat.duration(seconds))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

/// One of a few symbols, in a slot as wide and tall as the largest of them, so swapping
/// symbols never resizes the button (or the slider beside it). Only `shown` is drawn: the
/// others are laid out hidden behind it, so nothing cross-fades when it changes.
private struct StableSymbol: View {
    let shown: String
    let options: [String]

    var body: some View {
        // The hidden options size the slot; the shown symbol sits over them.
        ZStack {
            ForEach(options, id: \.self) { Image(systemName: $0) }
        }
        .hidden()
        .overlay { Image(systemName: shown) }
        .accessibilityHidden(true)
    }
}

#endif

/// Keyboard control (Mac, and iPad with a hardware keyboard): ←/→ page, Esc closes,
/// Space plays / pauses a video, ⌘I toggles the info.
struct ViewerKeyCommands: View {
    let model: ViewerModel
    let onClose: () -> Void

    var body: some View {
        Group {
            Button("Previous") { model.step(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next") { model.step(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("Close", action: onClose)
                .keyboardShortcut(.cancelAction)
            Button("Play or Pause") { model.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
            Button("Info") {
                withAnimation { model.showInfo.toggle() }
            }
            .keyboardShortcut("i", modifiers: .command)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

#if os(macOS)
private extension View {
    /// The Mac's main action in the bar (Edit): the system's prominent style, at the extra-large
    /// size, the bar's own height for its items, so it is as tall as Back and the Info / Share group.
    @ViewBuilder
    func viewerMainAction(_ isMain: Bool) -> some View {
        if isMain {
            buttonStyle(.glassProminent).controlSize(.extraLarge)
        } else {
            self
        }
    }
}
#endif
