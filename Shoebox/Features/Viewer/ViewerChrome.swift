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

#if os(iOS)
/// The auto-hiding controls drawn over the media, arranged like Photos: back button and
/// date / time pill on top (a ⋯ menu at the top right when the presenter supplies one);
/// video transport and filmstrip floating at the bottom, over a row of glass buttons.
struct ViewerChrome: View {
    let model: ViewerModel
    var actions = ViewerActions()
    /// How far the stacked info panel is in (0 with no stacked info): the top bar, the
    /// filmstrip and the video controls fade out in step with it; the button row stays.
    var infoProgress: CGFloat = 0
    let onClose: () -> Void

    /// Gone half way in, so the filmstrip never sits over the rising panel.
    private var barsOpacity: CGFloat { max(0, 1 - infoProgress * 2) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .opacity(barsOpacity)
                .allowsHitTesting(infoProgress < 0.5)
                .accessibilityHidden(infoProgress >= 0.5)
            Spacer(minLength: 0)
            ViewerBottomBar(model: model)
                .opacity(barsOpacity)
                .allowsHitTesting(infoProgress < 0.5)
                .accessibilityHidden(infoProgress >= 0.5)
            ViewerToolbarRow(model: model, actions: actions)
                .dismissFade(.bars, model.dismissal)
                .padding(.top, 10)
                .padding(.bottom, 4)
        }
    }

    private var topBar: some View {
        GlassEffectContainer {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("Close")

                Spacer(minLength: 0)

                if !actions.menu.isEmpty, let item = model.currentItem {
                    Menu {
                        ForEach(actions.menu) { action in
                            Button(role: action.role) {
                                action.perform(item)
                            } label: {
                                Label(action.title, systemImage: action.systemImage)
                            }
                            .disabled(!action.isEnabled(item))
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 30, height: 30)
                    }
                    .accessibilityLabel("More")
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .overlay {
                if let item = model.currentItem {
                    ViewerTitle(date: item.date)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 6)
                        // Photos' pill is about twice as wide as its text needs.
                        .frame(minWidth: 160)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.horizontal, 58)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// Photos' bottom row: a glass circle on the left, a glass capsule of buttons in the
/// middle (Info, then any extra centre actions), a glass circle on the right. Stays on
/// screen while the stacked info is shown: it holds the way back out.
struct ViewerToolbarRow: View {
    let model: ViewerModel
    let actions: ViewerActions

    private static let height: CGFloat = 48

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 0) {
                slot(actions.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                centerGroup
                slot(actions.trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
    }

    @ViewBuilder
    private func slot(_ action: ViewerAction?) -> some View {
        if let action, let item = model.currentItem {
            if action.deletesWithPopUp {
                DeletePopUpButton(item: item, title: action.title, systemImage: action.systemImage,
                                  isEnabled: action.isEnabled(item))
                    .frame(width: Self.height, height: Self.height)
            } else {
                Button(role: action.role) {
                    action.perform(item)
                } label: {
                    Image(systemName: action.systemImage)
                        .font(.system(size: 19))
                        .frame(width: Self.height, height: Self.height)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!action.isEnabled(item))
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel(action.title)
            }
        }
    }

    private var centerGroup: some View {
        HStack(spacing: 0) {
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

            if let item = model.currentItem {
                ForEach(actions.center) { action in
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
        .buttonStyle(.plain)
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

/// Video transport and filmstrip. Floating over the media on iOS, as in Photos; a strip
/// with the position below the media on the Mac, so a fitted photo is never partly covered.
struct ViewerBottomBar: View {
    let model: ViewerModel

    /// Swiping the viewer down takes the filmstrip away first on an iPhone; on an iPad
    /// it goes with the rest of the bars.
    private static var filmstripFadesWithBars: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        true
        #endif
    }

    private var videoPlayback: VideoPlayback? {
        guard model.currentItem?.kind == .video, let playback = model.playback, !playback.failed else { return nil }
        return playback
    }

    var body: some View {
        #if os(iOS)
        VStack(spacing: 12) {
            if let playback = videoPlayback {
                VideoTransportCapsule(playback: playback, onToggleMute: { model.toggleMuted() })
                    .padding(.horizontal, 18)
                    .frame(maxWidth: 560)
                    .dismissFade(.bars, model.dismissal)
            }
            FilmstripView(model: model)
                .dismissFade(.filmstrip(fadesWithBars: Self.filmstripFadesWithBars), model.dismissal)
        }
        #else
        VStack(spacing: 6) {
            if let playback = videoPlayback {
                VideoTransportBar(playback: playback, onToggleMute: { model.toggleMuted() })
                    .padding(.horizontal, 16)
                    .frame(maxWidth: 640)
            }
            FilmstripView(model: model)
                .dismissFade(.filmstrip(fadesWithBars: Self.filmstripFadesWithBars), model.dismissal)
            Text(ViewerFormat.position(index: model.index, count: model.count))
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Item \(ViewerFormat.position(index: model.index, count: model.count))")
        }
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.bar)
        #endif
    }
}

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
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel(playback.hasNoSound ? "Sound Removed" : playback.isMuted ? "Unmute" : "Mute")
            .disabled(playback.hasNoSound)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .frame(height: 44)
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
