import SwiftUI

/// Buttons the presenter adds to the viewer's chrome, laid out as in Photos: one glass
/// circle at the bottom left, extra buttons in the bottom centre group (after Info), one
/// glass circle at the bottom right, and a ⋯ menu at the top right. Every slot is empty
/// by default, and an empty slot draws nothing.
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
    /// The action deletes the item: the button asks first in a pop-up that grows out of
    /// it, as Photos' trash button does (`DeletePopUpButton`), and `perform` is not used.
    var deletesWithPopUp = false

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

    /// The menu for `item`; empty with no item on screen.
    static func entries(for actions: [ViewerAction], item: MediaItem?) -> [ViewerMenuEntry] {
        guard let item else { return [] }
        return actions.map { action in
            ViewerMenuEntry(id: action.id, title: action.title, systemImage: action.systemImage,
                            isDestructive: action.role == .destructive, isEnabled: action.isEnabled(item))
        }
    }
}

#if os(iOS)
/// The auto-hiding controls drawn over the media, laid out as in Photos (see
/// `ViewerChromeLayout`): a solid band in the viewer's background colour across the top,
/// holding the back button, the date / time pill and a ⋯ menu, and one across the bottom
/// holding the row of glass buttons. The filmstrip and the video controls float over
/// the media just above the bottom band. In landscape, and on iPad, every action moves
/// into the top row and there is no bottom band. The media keeps its full-screen fit:
/// the bands just cover its edges, and go with the rest of the chrome.
struct ViewerChrome: View {
    let model: ViewerModel
    var actions = ViewerActions()
    /// How far the stacked info panel is in (0 with no stacked info): the top bar, the
    /// bands, the filmstrip and the video controls fade out in step with it; the button
    /// row stays.
    var infoProgress: CGFloat = 0
    /// Info is a card over the media (iPad), drawn here with the other controls.
    var showsInfoCard = false
    let onClose: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    /// Gone half way in, so the filmstrip never sits over the rising panel.
    private var barsOpacity: CGFloat { max(0, 1 - infoProgress * 2) }

    private var actionsOnTop: Bool {
        ViewerChromeLayout.actionsOnTop(regularWidth: horizontalSizeClass == .regular,
                                        compactHeight: verticalSizeClass == .compact)
    }

    private static func aspectRatio(of item: MediaItem) -> CGFloat? {
        guard let width = item.pixelWidth, let height = item.pixelHeight, width > 0, height > 0 else { return nil }
        return CGFloat(width) / CGFloat(height)
    }

    /// Swiping the viewer down takes the filmstrip away first on an iPhone; on an iPad
    /// it goes with the rest of the bars.
    private static var filmstripFadesWithBars: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var videoPlayback: VideoPlayback? {
        guard model.currentItem?.kind == .video, let playback = model.playback, !playback.failed else { return nil }
        return playback
    }

    var body: some View {
        // The safe area's frame against the full screen's gives the insets; a reader that
        // ignores the safe area reports none of its own.
        GeometryReader { safeProxy in
            GeometryReader { proxy in
                let safeFrame = safeProxy.frame(in: .global)
                let fullFrame = proxy.frame(in: .global)
                let layout = ViewerChromeLayout(
                    size: proxy.size,
                    safeArea: .init(top: max(0, safeFrame.minY - fullFrame.minY),
                                    leading: max(0, safeFrame.minX - fullFrame.minX),
                                    bottom: max(0, fullFrame.maxY - safeFrame.maxY),
                                    trailing: max(0, fullFrame.maxX - safeFrame.maxX)),
                    actionsOnTop: actionsOnTop,
                    isPad: UIDevice.current.userInterfaceIdiom == .pad)
                content(layout, size: proxy.size)
            }
            .ignoresSafeArea()
        }
    }

    private func content(_ layout: ViewerChromeLayout, size: CGSize) -> some View {
            ZStack(alignment: .top) {
                bands(layout)
                    .opacity(barsOpacity)

                topRow(layout)
                    .frame(height: ViewerChromeLayout.topRowHeight)
                    .padding(.horizontal, layout.topRowSideMargin)
                    .padding(.top, layout.topRowMinY)
                    .opacity(barsOpacity)
                    .allowsHitTesting(infoProgress < 0.5)
                    .accessibilityHidden(infoProgress >= 0.5)

                floatingControls(layout)
                    .opacity(barsOpacity)
                    .allowsHitTesting(infoProgress < 0.5)
                    .accessibilityHidden(infoProgress >= 0.5)

                if showsInfoCard, model.showInfo, let item = model.currentItem {
                    infoCard(item, frame: layout.infoCardFrame)
                }

                if let buttonRowMaxY = layout.buttonRowMaxY {
                    ViewerToolbarRow(model: model, actions: actions)
                        .dismissFade(.bars, model.dismissal)
                        .padding(.leading, layout.buttonRowInsets.leading)
                        .padding(.trailing, layout.buttonRowInsets.trailing)
                        .padding(.top, buttonRowMaxY - ViewerChromeLayout.buttonRowHeight)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
    }

    /// Info as Photos shows it on iPad: a card in the top-trailing corner that fades in
    /// growing slightly from the info button's side, and leaves the media alone.
    private func infoCard(_ item: MediaItem, frame: CGRect) -> some View {
        InfoPanelView(item: item, isFloating: true, maxHeight: frame.height)
            .frame(width: frame.width)
            .padding(.leading, frame.minX)
            .padding(.top, frame.minY)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topTrailing)))
    }

    /// Solid strips in the viewer's background colour behind the top row and the button
    /// row, each with a hairline where it meets the media.
    private func bands(_ layout: ViewerChromeLayout) -> some View {
        ZStack(alignment: .top) {
            ViewerBand(hairlineEdge: .bottom)
                .frame(height: layout.topBandHeight)
            if let minY = layout.bottomBandMinY {
                ViewerBand(hairlineEdge: .top)
                    .frame(height: layout.bottomBandHeight)
                    .padding(.top, minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The video controls and the filmstrip, over the media just above the bottom band.
    private func floatingControls(_ layout: ViewerChromeLayout) -> some View {
        ZStack(alignment: .top) {
            if let playback = videoPlayback {
                let span = layout.videoControlsSpan(aspectRatio: model.currentItem.flatMap(Self.aspectRatio))
                VideoTransportCapsule(playback: playback, onToggleMute: { model.toggleMuted() })
                    .frame(width: span.width)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, span.minX)
                    .padding(.top, layout.videoControlsMinY)
                    .dismissFade(.bars, model.dismissal)
            }
            FilmstripView(model: model)
                .padding(.top, layout.filmstripMinY)
                .dismissFade(.filmstrip(fadesWithBars: Self.filmstripFadesWithBars), model.dismissal)
        }
    }

    @ViewBuilder
    private func topRow(_ layout: ViewerChromeLayout) -> some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Close")

                if layout.actionsOnTop, let leading = actions.leading {
                    ViewerToolbarRow.circleButton(leading, model: model, size: ViewerChromeLayout.topRowHeight)
                }

                Spacer(minLength: 0)

                if layout.actionsOnTop {
                    ViewerToolbarRow(model: model, actions: actions, onTop: true)
                } else if !actions.menu.isEmpty {
                    ViewerMenuButton(model: model, actions: actions)
                        .equatable()
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                }
            }
            .frame(maxHeight: .infinity)
            .overlay {
                if let item = model.currentItem {
                    ViewerTitle(date: item.date)
                        .padding(.horizontal, 18)
                        .frame(minWidth: 160)
                        .frame(maxHeight: .infinity)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.horizontal, 58)
                }
            }
        }
    }
}

/// A strip in the viewer's own background colour (white in light mode, black in dark),
/// with a 1 px hairline on the edge that meets the media, as Photos draws its bars.
private struct ViewerBand: View {
    let hairlineEdge: VerticalEdge

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(.background)
            .overlay(alignment: hairlineEdge == .top ? .top : .bottom) {
                Rectangle()
                    .fill(Color.primary.opacity(0.1))
                    .frame(height: 1 / displayScale)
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
    var width: CGFloat = 30
    let perform: (_ actionID: String) -> Void

    init(model: ViewerModel, actions: ViewerActions, width: CGFloat = 30) {
        entries = ViewerMenuEntry.entries(for: actions.menu, item: model.currentItem)
        self.width = width
        perform = { [model] id in
            guard let item = model.currentItem, let action = actions.menu.first(where: { $0.id == id }),
                  action.isEnabled(item) else { return }
            action.perform(item)
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries == rhs.entries && lhs.width == rhs.width
    }

    var body: some View {
        if !entries.isEmpty {
            Menu {
                ForEach(entries) { entry in
                    Button(role: entry.isDestructive ? .destructive : nil) {
                        perform(entry.id)
                    } label: {
                        Label(entry.title, systemImage: entry.systemImage)
                    }
                    .disabled(!entry.isEnabled)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(width: width, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
    }
}

/// Photos' bottom row: a glass circle on the left, a glass capsule of buttons in the
/// middle (Info, then any extra centre actions), a glass circle on the right. Stays on
/// screen while the stacked info is shown: it holds the way back out.
///
/// With `onTop` (landscape, iPad) it is the capsule at the right of the top row
/// instead: the centre actions, Info, the trailing action and the ⋯ menu.
struct ViewerToolbarRow: View {
    let model: ViewerModel
    let actions: ViewerActions
    var onTop = false

    private static let height: CGFloat = ViewerChromeLayout.buttonRowHeight

    var body: some View {
        if onTop {
            topCapsule
        } else {
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 0) {
                    slot(actions.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    centerGroup
                    slot(actions.trailing)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
    }

    @ViewBuilder
    private func slot(_ action: ViewerAction?) -> some View {
        if let action {
            Self.circleButton(action, model: model, size: Self.height)
        }
    }

    @ViewBuilder
    static func circleButton(_ action: ViewerAction, model: ViewerModel, size: CGFloat) -> some View {
        if let item = model.currentItem {
            if action.deletesWithPopUp {
                DeletePopUpButton(item: item, title: action.title, systemImage: action.systemImage,
                                  isEnabled: action.isEnabled(item))
                    .frame(width: size, height: size)
            } else {
                Button(role: action.role) {
                    action.perform(item)
                } label: {
                    Image(systemName: action.systemImage)
                        .font(.system(size: size > 44 ? 19 : 17))
                        .frame(width: size, height: size)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!action.isEnabled(item))
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(action.title)
            }
        }
    }

    private var infoButton: some View {
        Button {
            withAnimation(.interpolatingSpring(ViewerModel.infoSpring)) { model.showInfo.toggle() }
        } label: {
            Image(systemName: model.showInfo ? "info.circle.fill" : "info.circle")
                .font(.system(size: 19))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Self.height + 4, height: Self.height)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Info")
        .accessibilityValue(model.showInfo ? "Shown" : "Hidden")
    }

    @ViewBuilder
    private func plainButtons(_ list: [ViewerAction]) -> some View {
        if let item = model.currentItem {
            ForEach(list) { action in
                Button(role: action.role) {
                    action.perform(item)
                } label: {
                    Image(systemName: action.systemImage)
                        .font(.system(size: 19))
                        .frame(width: Self.height + 4, height: Self.height)
                        .contentShape(Rectangle())
                }
                .disabled(!action.isEnabled(item))
                .accessibilityLabel(action.title)
            }
        }
    }

    private var centerGroup: some View {
        HStack(spacing: 0) {
            infoButton
            plainButtons(actions.center)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    /// As in Photos' landscape top row: Adjust, Info, Delete, ⋯ in one capsule.
    private var topCapsule: some View {
        HStack(spacing: 0) {
            plainButtons(actions.center)
            infoButton
            if let trash = actions.trailing, trash.deletesWithPopUp, let item = model.currentItem {
                DeletePopUpButton(item: item, title: trash.title, systemImage: trash.systemImage,
                                  isEnabled: trash.isEnabled(item), drawsOwnBackground: false)
                    .frame(width: Self.height + 4, height: ViewerChromeLayout.topRowHeight)
            } else {
                plainButtons(actions.trailing.map { [$0] } ?? [])
            }
            if !actions.menu.isEmpty {
                ViewerMenuButton(model: model, actions: actions, width: Self.height + 4)
                    .equatable()
            }
        }
        .buttonStyle(.plain)
        .frame(height: ViewerChromeLayout.topRowHeight)
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

#elseif os(macOS)
/// On the Mac the viewer's close / title / info controls live in the window toolbar,
/// replacing the browser's title, search field and grid controls while it is open.
struct ViewerToolbar: ToolbarContent {
    let model: ViewerModel
    var actions = ViewerActions()
    let onClose: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: onClose) {
                Label("Back", systemImage: "chevron.backward")
            }
            .help("Back to the grid (Esc)")
        }

        ToolbarItem(placement: .principal) {
            if let item = model.currentItem {
                ViewerTitle(date: item.date)
                    .padding(.horizontal, 12)
            }
        }
        .sharedBackgroundVisibility(.hidden)

        ToolbarItem(placement: .primaryAction) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { model.showInfo.toggle() }
            } label: {
                Label("Info", systemImage: model.showInfo ? "info.circle.fill" : "info.circle")
            }
            .help("Info (⌘I)")
            .accessibilityValue(model.showInfo ? "Shown" : "Hidden")
        }

        // As in Photos for Mac: Share and Edit beside Info. Delete is ⌫ and the Image menu.
        if let item = model.currentItem {
            ToolbarItem(placement: .primaryAction) {
                ShareButton(item: item)
                    .help("Share")
            }
            ForEach(actions.center) { action in
                ToolbarItem(placement: .primaryAction) {
                    Button(role: action.role) {
                        action.perform(item)
                    } label: {
                        Label(action.title, systemImage: action.systemImage)
                    }
                    .disabled(!action.isEnabled(item))
                    .help(action.title)
                }
            }
        }
    }
}
#endif

/// The two lines above the media, as in Photos: when it was taken ("Today", "Wednesday",
/// "30 October", "5 March 2023") over the time of day. The file name is in the info panel.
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

#if os(macOS)
/// Video transport, filmstrip and position, in a strip below the media, so a fitted photo
/// is never partly covered. (On iOS `ViewerChrome` floats these over the media.)
struct ViewerBottomBar: View {
    let model: ViewerModel

    private var videoPlayback: VideoPlayback? {
        guard model.currentItem?.kind == .video, let playback = model.playback, !playback.failed else { return nil }
        return playback
    }

    var body: some View {
        VStack(spacing: 6) {
            if let playback = videoPlayback {
                VideoTransportBar(playback: playback, onToggleMute: { model.toggleMuted() })
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 640)
            }
            FilmstripView(model: model)
                .dismissFade(.filmstrip(fadesWithBars: true), model.dismissal)
            Text(ViewerFormat.position(index: model.index, count: model.count))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Item \(ViewerFormat.position(index: model.index, count: model.count))")
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.bar)
    }
}
#endif

#if os(iOS)
/// Photos' video controls: a floating glass capsule with a monochrome play / pause glyph,
/// a thin knobless progress bar that thickens under the finger (and shows the times only
/// then), and a mute glyph. Deliberately the app's own controls: no AirPlay route picker,
/// Picture in Picture or sharing can appear here.
struct VideoTransportCapsule: View {
    let playback: VideoPlayback
    let onToggleMute: () -> Void

    @State private var isScrubbing = false

    var body: some View {
        HStack(spacing: 10) {
            Button {
                playback.toggle()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

            if isScrubbing {
                timeLabel(playback.currentTime.rounded(.down))
                    .transition(.opacity)
            }

            VideoProgressBar(playback: playback, isScrubbing: $isScrubbing)

            if isScrubbing {
                timeLabel(max(playback.duration - playback.currentTime, 0).rounded(.up), prefix: "-")
                    .transition(.opacity)
            }

            Button {
                onToggleMute()
            } label: {
                Image(systemName: playback.isMuted || playback.hasNoSound ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15))
                    // Swaps at once, as in Photos: no symbol effect, whatever the transaction.
                    .contentTransition(.identity)
                    .transaction { $0.animation = nil }
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel(playback.hasNoSound ? "Sound Removed" : playback.isMuted ? "Unmute" : "Mute")
            .disabled(playback.hasNoSound)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .frame(height: ViewerChromeLayout.videoControlsHeight)
        .glassEffect(.regular, in: .capsule)
        .animation(.easeOut(duration: 0.15), value: isScrubbing)
    }

    private func timeLabel(_ seconds: Double, prefix: String = "") -> some View {
        Text(prefix + ViewerFormat.duration(seconds))
            .font(.caption.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
    }
}

/// A thin capsule filled up to the playhead, without a knob. A drag anywhere on it
/// scrubs; it thickens while it does.
private struct VideoProgressBar: View {
    let playback: VideoPlayback
    @Binding var isScrubbing: Bool

    var body: some View {
        GeometryReader { proxy in
            let fraction = playback.duration > 0 ? min(max(playback.currentTime / playback.duration, 0), 1) : 0
            let thickness: CGFloat = isScrubbing ? 8 : 4
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(.primary)
                    .frame(width: max(thickness, proxy.size.width * fraction))
                    .opacity(fraction > 0 ? 1 : 0)
            }
            .frame(height: thickness)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isScrubbing {
                            isScrubbing = true
                            playback.setScrubbing(true)
                        }
                        let x = min(max(value.location.x / max(proxy.size.width, 1), 0), 1)
                        playback.seek(to: x * playback.duration)
                    }
                    .onEnded { _ in
                        isScrubbing = false
                        playback.setScrubbing(false)
                    }
            )
            .animation(.easeOut(duration: 0.15), value: isScrubbing)
        }
        .frame(height: 34)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(ViewerFormat.duration(playback.currentTime)) of \(ViewerFormat.duration(playback.duration))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: playback.seek(to: playback.currentTime + 5)
            case .decrement: playback.seek(to: playback.currentTime - 5)
            @unknown default: break
            }
        }
    }
}
#endif

/// The Mac's transport: play / pause, scrubber, times and mute. Deliberately the app's own
/// controls: no AirPlay route picker, Picture in Picture or sharing can appear here.
struct VideoTransportBar: View {
    let playback: VideoPlayback
    let onToggleMute: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button {
                playback.toggle()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")

            Text(ViewerFormat.duration(playback.currentTime.rounded(.down)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Slider(
                value: Binding(get: { playback.currentTime }, set: { playback.seek(to: $0) }),
                in: 0...max(playback.duration, 0.1),
                onEditingChanged: { playback.setScrubbing($0) }
            )
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(ViewerFormat.duration(playback.currentTime)) of \(ViewerFormat.duration(playback.duration))")

            Text("-" + ViewerFormat.duration(max(playback.duration - playback.currentTime, 0).rounded(.up)))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)

            Button {
                onToggleMute()
            } label: {
                Image(systemName: playback.isMuted || playback.hasNoSound ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playback.hasNoSound ? "Sound Removed" : playback.isMuted ? "Unmute" : "Mute")
            .disabled(playback.hasNoSound)
        }
        .buttonStyle(.borderless)
    }
}

/// Keyboard control (Mac, and iPad with a hardware keyboard): ←/→ page, Esc closes,
/// Space plays / pauses a video, ⌘I toggles the info panel.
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
                withAnimation(.snappy(duration: 0.25)) { model.showInfo.toggle() }
            }
            .keyboardShortcut("i", modifiers: .command)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
