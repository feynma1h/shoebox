import SwiftUI

#if os(iOS)
/// The auto-hiding controls drawn over the media, arranged like Photos: back button,
/// date / time capsule and info button on top; video transport, filmstrip and position
/// at the bottom. Read-only app: no share, favourite, edit or delete.
struct ViewerChrome: View {
    let model: ViewerModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Spacer(minLength: 0)
            // With the info panel stacked under the media, the panel takes this space.
            if !model.infoCoversChrome {
                ViewerBottomBar(model: model)
                    .transition(.opacity)
            }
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

                Button {
                    withAnimation(.snappy(duration: 0.3)) { model.showInfo.toggle() }
                } label: {
                    Image(systemName: model.showInfo ? "info.circle.fill" : "info.circle")
                        .font(.system(size: 19, weight: .regular))
                        .frame(width: 30, height: 30)
                }
                .accessibilityLabel("Info")
                .accessibilityValue(model.showInfo ? "Shown" : "Hidden")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .overlay {
                // Photos drops the title while its info is up: the date is in the panel then.
                if let item = model.currentItem, !model.infoCoversChrome {
                    ViewerTitle(date: item.date)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.horizontal, 58)
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

#elseif os(macOS)
/// On the Mac the viewer's close / title / info controls live in the window toolbar,
/// replacing the browser's title, search field and grid controls while it is open.
struct ViewerToolbar: ToolbarContent {
    let model: ViewerModel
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

/// Video transport, filmstrip and position. Overlaid on the media on iOS; a strip
/// below it on the Mac, so a fitted photo is never partly covered.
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

    var body: some View {
            VStack(spacing: 6) {
                if model.currentItem?.kind == .video, let playback = model.playback, !playback.failed {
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
    }
}

/// Play / pause, scrubber, times and mute. Deliberately the app's own controls:
/// no AirPlay route picker, Picture in Picture or sharing can appear here.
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
                Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 15))
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(playback.isMuted ? "Unmute" : "Mute")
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
