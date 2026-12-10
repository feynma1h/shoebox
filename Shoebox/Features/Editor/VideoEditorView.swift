import SwiftUI

/// Photos' video editor: Video (trim the clip, mute its sound), Adjust, Filters and
/// Crop, with the photo editor's tools working on the frame at the playhead and the
/// player showing the edit live. Done stores the recipe (see `EditStore`); the viewer
/// then plays the edited video. As in Photos, the Video tab has a mute button beside
/// the cancel button (after Info on the Mac), and the other tabs Undo / Redo.
struct VideoEditorView: View {
    let item: MediaItem
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @State private var model: VideoEditorModel
    @State private var confirmingRevert = false
    @State private var isSavingCopy = false
    /// Where the Mac's photo bar has its items (`EditorPhotoBar`).
    @State private var photoBar = EditorPhotoBar()
    @State private var saveCopyError: String?
    /// The Mac's Info card (`showInfo`), the viewer's own.
    @State private var info = ViewerModel()
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isRegular: Bool { sizeClass == .regular }
    #else
    private var isRegular: Bool { true }
    #endif

    init(item: MediaItem, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _model = State(initialValue: VideoEditorModel(item: item))
    }

    private var editor: EditorModel { model.editor }
    /// Hidden while editing on the Mac (see `EditorLibrarySidebar`).
    private var librarySidebar = EditorLibrarySidebar()
    /// The Mac's panel beside the video (`EditorPanelSlot`), shown from the start.
    @Environment(\.editorPanelSlot) private var panelSlot

    /// The Mac's Revert to Original, once there is an edit to revert.
    private var revertToOriginal: (() -> Void)? {
        #if os(macOS)
        guard editor.state == .ready, editor.hasEdits else { return nil }
        return { withAnimation(.snappy) { editor.clearEdits() } }
        #else
        nil
        #endif
    }

    /// Closes the editor, giving the library's sidebar back as it was.
    private func close() {
        #if os(macOS)
        librarySidebar.restore()
        onClose()
        #else
        onClose()
        #endif
    }

    var body: some View {
        content
            .task {
                await model.load(library: library)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                #endif
            }
            .onAppear {
                librarySidebar.hide()
                #if os(macOS)
                panelSlot?.isPresented = true
                #endif
            }
            .onDisappear {
                model.teardown()
                librarySidebar.restore()
            }
            .confirmationDialog("Revert to Original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) {
                    model.revertToOriginal()
                    close()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All edits to this video will be removed. The file on the drive was never changed.")
            }
            .alert("Couldn’t Save a Copy", isPresented: Binding(get: { saveCopyError != nil }, set: { if !$0 { saveCopyError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveCopyError ?? "")
            }
    }

    @ViewBuilder
    private var content: some View {
        if case .notEditable(let reason) = model.state {
            EditorNotEditable(reason: reason, systemImage: "video.badge.exclamationmark", close: close)
        } else {
            layout
        }
    }

    // MARK: Layout

    private var layout: some View {
        NavigationStack {
            EditorScaffold(isRegular: isRegular, minPictureWidth: photoBar.minWidth,
                           cropping: model.tab == .crop && !editor.isDraggingCrop) {
                stage
                    #if os(macOS)
                    .editorInfoCard(item: item, model: info)
                    #endif
            } panel: {
                if model.tab == .video {
                    videoControls(keepsRulerRoom: true)
                } else {
                    tools(axis: .horizontal)
                }
            } column: {
                if model.tab == .video {
                    videoColumn
                } else {
                    tools(axis: .vertical)
                }
            } bottom: {
                if model.tab == .video {
                    videoControls(keepsRulerRoom: false)
                        .padding(.top)
                        .transition(.opacity)
                }
            } modes: {
                EditorModePill(axis: .vertical, modes: VideoEditorModel.Tab.allCases, mode: $model.tab, symbol: \.symbol, title: \.title)
            }
            .editorHoldToShowOriginal(Binding(get: { editor.showsOriginal }, set: { editor.showsOriginal = $0 }))
            .background {
                EditorUndoShortcuts(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                #if os(macOS)
                EditorCancelShortcut(hasChanges: model.hasChanges, close: close)
                #endif
            }
            .toolbar { toolbar(.photo) }
            .focusedSceneValue(\.editorSaveCopy, canSaveCopy ? EditorSaveCopyAction(item: item.id, perform: saveCopy) : nil)
            .navigationTitle(model.tab.title)
            #if os(iOS)
            .toolbarTitleDisplayMode(.inline)
            // On narrow screens the bar has no room for it, and the picker below names the tab.
            .toolbar(removing: isRegular ? nil : .title)
            .statusBarHidden(!isRegular)
            #endif
        }
        #if os(macOS)
        .editorPanel(refresh: isSavingCopy) {
            Group {
                if model.tab == .video {
                    MacVideoSidebar(model: model)
                } else {
                    MacEditorSidebar(model: editor)
                        .disabled(editor.state != .ready)
                }
            }
            .toolbar { toolbar(.panel) }
        }
        #endif
    }

    /// The Video tab's column on iPad: only the tab's name and the trimmed length (the trim
    /// bar is under the video), laid out as the other tabs' columns so it is as wide as they are
    /// and the picture doesn't move.
    private var videoColumn: some View {
        EditorPanel(axis: .vertical) {
            videoName
        } row: {
            Color.clear
        } ruler: {
            Color.clear
        }
    }

    private var videoName: some View {
        EditorNamePill(title: model.isTrimmed
                       ? String(localized: "Trimmed \(ViewerFormat.duration(model.trim.length.rounded()))")
                       : String(localized: "Video"))
            .monospacedDigit()
    }

    /// Adjust, Filters and Crop's controls, along the bottom (`.horizontal`) or in the column (`.vertical`).
    @ViewBuilder
    private func tools(axis: Axis) -> some View {
        Group {
            switch model.tab {
            case .video: EmptyView()
            case .adjust: AdjustToolDial(model: editor, axis: axis)
            case .filters: FilterStrip(model: editor, axis: axis)
            case .crop: CropStraightenControls(model: editor, axis: axis)
            }
        }
        .disabled(editor.state != .ready)
    }

    /// The Video tab's controls: the trimmed length, then the trim bar, in the same rows as the
    /// other tabs' name and dial (`keepsRulerRoom` keeps the ruler's room too, so the panel
    /// along the bottom doesn't change height).
    private func videoControls(keepsRulerRoom: Bool) -> some View {
        EditorPanel(axis: .horizontal) {
            videoName
        } row: {
            VideoTrimBar(model: model)
                .disabled(model.state != .ready)
        } ruler: {
            if keepsRulerRoom { Color.clear }
        }
        .padding(.horizontal)
    }

    // MARK: Stage

    /// The video, or in Adjust, Filters and Crop the edited frame at the playhead (the
    /// video shows again while it plays or is scrubbed). The player sits exactly over the
    /// crop of the frame, so either can show without the picture moving, and going into
    /// or out of Crop zooms the frame as in the photo editor. In Adjust and Filters a small
    /// transport lies over the bottom of the frame.
    private var stage: some View {
        let cropping = model.tab == .crop
        let showsScrubber = model.tab == .adjust || model.tab == .filters
        let insets = cropping ? EditorLayout.cropInsets : EditorLayout.insets
        return GeometryReader { geometry in
            let container = CGRect(origin: .zero, size: geometry.size)
            let videoRect = editor.displayed.map {
                EditorCanvasLayout(imageSize: CGSize(width: $0.image.width, height: $0.image.height), crop: $0.crop,
                                   in: container, insets: insets).cropRect
            } ?? EditorCanvasLayout(imageSize: videoSize ?? geometry.size, crop: editor.recipe.crop ?? .full,
                                    in: container, insets: insets).cropRect
            ZStack(alignment: .topLeading) {
                EditorCanvas(model: editor, insets: EditorLayout.insets, cropInsets: EditorLayout.cropInsets)
                    .opacity(model.showsFrame ? 1 : 0)
                    .allowsHitTesting(model.showsFrame)
                playerView
                    .frame(width: videoRect.width, height: videoRect.height)
                    .position(x: videoRect.midX, y: videoRect.midY)
                    .opacity(model.showsFrame ? 0 : 1)
                    .allowsHitTesting(!model.showsFrame)
                if showsScrubber {
                    VideoInlineScrubber(model: model)
                        .padding()
                        .frame(width: videoRect.width, height: videoRect.height, alignment: .bottom)
                        .position(x: videoRect.midX, y: videoRect.midY)
                        .disabled(model.state != .ready)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut, value: model.showsFrame)
        }
    }

    /// The video's size from the library, for placing the player before the editor has
    /// its first frame (so opening straight into Crop is already zoomed).
    private var videoSize: CGSize? {
        guard let width = item.pixelWidth, let height = item.pixelHeight, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    private var playerView: some View {
        ZStack {
            if let player = model.player {
                PlayerLayerView(player: player)
            } else {
                ProgressView().controlSize(.large)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.togglePlay() }
        .accessibilityElement()
        .accessibilityLabel("Video, \(item.filename)")
        .accessibilityAddTraits(.startsMediaSession)
        .accessibilityAction { model.togglePlay() }
    }

    // MARK: Top bar

    /// Mute is an edit (Photos removes the sound from the edited video), so it can be undone.
    private var muteButton: some View {
        Button(model.isMuted ? "Unmute" : "Mute",
               systemImage: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
               action: model.toggleMute)
            .contentTransition(.symbolEffect(.replace))
            .disabled(model.state != .ready)
            .help(model.isMuted ? "Put the sound back" : "Remove the sound")
    }

    private func done() {
        model.commit()
        close()
    }

    /// Save as Copy is possible once there is an edit and the drive can be written to.
    private var canSaveCopy: Bool {
        model.state == .ready && !model.recipe.isEmpty && !isSavingCopy
            && library.writeAccess(for: item.sourceID).isAllowed
    }

    /// Exports the edited video next to the original as a new file, then closes without
    /// changing the original's own edit.
    private func saveCopy() {
        isSavingCopy = true
        model.pause()
        let recipe = model.recipe
        Task {
            defer { isSavingCopy = false }
            do {
                try await library.saveEditedVideoCopy(of: item, recipe: recipe)
                close()
            } catch {
                saveCopyError = error.localizedDescription
            }
        }
    }

    private func toolbar(_ part: EditorToolbarPart) -> some ToolbarContent {
        EditorToolbar(isRegular: isRegular, modes: VideoEditorModel.Tab.allCases, mode: $model.tab, title: { $0.title }, symbol: { $0.symbol },
                      hasChanges: model.hasChanges, canFinish: model.state == .ready && !isSavingCopy,
                      isSaving: isSavingCopy, showsInfo: $info.showInfo,
                      revertToOriginal: revertToOriginal, part: part, photoBar: $photoBar, close: close, done: done) {
            // Mute in the Video tab, rotate and flip in Crop, Undo / Redo in the others (⌘Z works in every tab).
            // On the Mac, Rotate and Auto Enhance in every picture tab.
            switch model.tab {
            case .video: muteButton
            #if os(macOS)
            case .adjust, .filters, .crop: EditorMacTools(model: editor)
            #else
            case .crop: EditorCropTools(model: editor)
            case .adjust, .filters:
                EditorUndoButtons(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                    .disabled(model.state != .ready)
            #endif
            }
        } trailing: {
            #if os(iOS)
            if model.tab == .crop {
                EditorAspectMenu(model: editor)
            }
            #endif
        } more: {
            Button(isSavingCopy ? "Saving…" : "Save as Copy", systemImage: "plus.square.on.square", action: saveCopy)
                .disabled(!canSaveCopy)
            #if os(iOS)
            if model.canRevert {
                Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                    confirmingRevert = true
                }
            }
            #endif
        }
    }
}

/// Photos' small transport over the frame in Adjust and Filters: play / pause, a scrubber over
/// the kept part, and the time played.
struct VideoInlineScrubber: View {
    @Bindable var model: VideoEditorModel
    @ScaledMetric(relativeTo: .caption) private var mark = Metrics.Editor.Scaled.mark

    var body: some View {
        let trim = model.trim
        let played = min(max(model.currentTime - trim.start, 0), trim.length)
        HStack {
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            Slider(value: Binding(get: { played }, set: { model.scrub(to: trim.start + $0) }),
                   in: 0...max(trim.length, .ulpOfOne)) { editing in
                if !editing { model.endScrub() }
            }
            .tint(.primary)
            .accessibilityLabel("Playback")
            .accessibilityValue(Text("\(Self.clock(played)) of \(Self.clock(trim.length))"))
            Text(Self.clock(played))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, mark)
        .glassEffect(.regular, in: .capsule)
        .accessibilityAction(named: model.isPlaying ? "Pause" : "Play") { model.togglePlay() }
    }

    /// "00:04", as Photos shows it.
    static func clock(_ seconds: Double) -> String {
        Duration.seconds(max(seconds, 0).rounded(.down)).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2)))
    }
}

/// Photos' trim bar: a grey rounded bar with the play button at its left and a strip of
/// frames. A handle at each end of the kept part (grey with white chevrons until the video
/// is trimmed, then a yellow frame with dark chevrons); outside it the frames are dimmed;
/// a white line marks the playhead. It fills the height it is given.
struct VideoTrimBar: View {
    @Bindable var model: VideoEditorModel
    @State private var isDragging = false
    @ScaledMetric(relativeTo: .body) private var mark = Metrics.Editor.Scaled.mark
    @ScaledMetric(relativeTo: .body) private var control = Metrics.Editor.Scaled.control

    /// The handles are drawn half as wide as they are to grab.
    private static let handleWidth = Metrics.Editor.Gesture.handleGrab / 2
    private static let space = "trimStrip"

    var body: some View {
        HStack(spacing: 0) {
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .foregroundStyle(.white)
            // As wide as a tool button.
            .frame(width: control)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            Rectangle()
                .fill(EditorStyle.background)
                .frame(width: 2)
            GeometryReader { geometry in
                strip(size: geometry.size)
            }
        }
        .background(.tertiary)
        .clipShape(RoundedRectangle(cornerRadius: 2 * mark, style: .continuous))
    }

    private func strip(size: CGSize) -> some View {
        let handle = Self.handleWidth, inset = mark, height = size.height
        let track = max(size.width - 2 * handle, 1)
        let duration = max(model.duration, .leastNonzeroMagnitude)
        let x: (Double) -> CGFloat = { handle + CGFloat(min(max($0 / duration, 0), 1)) * track }
        let startX = x(model.trim.start), endX = x(model.trim.end)
        let trimmed = model.isTrimmed
        let frameHeight = max(height - 2 * inset, 0)

        return ZStack(alignment: .topLeading) {
            frames(track: track, height: frameHeight)
                .frame(width: track, height: frameHeight)
                .offset(x: handle, y: inset)
                .contentShape(Rectangle())
                .gesture(scrubGesture(track: track, duration: duration))

            // Outside the trim: dimmed.
            Rectangle().fill(.black.secondary)
                .frame(width: max(startX - handle, 0), height: frameHeight)
                .offset(x: handle, y: inset)
                .allowsHitTesting(false)
            Rectangle().fill(.black.secondary)
                .frame(width: max(handle + track - endX, 0), height: frameHeight)
                .offset(x: endX, y: inset)
                .allowsHitTesting(false)

            // The frame around the kept part: yellow once trimmed.
            if trimmed {
                TrimFrame(handleWidth: handle, bar: inset, corner: mark)
                    .fill(Color.yellow)
                    .frame(width: endX - startX + 2 * handle, height: height)
                    .offset(x: startX - handle)
                    .allowsHitTesting(false)
            }
            chevron("chevron.compact.left", trimmed: trimmed, height: height).offset(x: startX - handle)
            chevron("chevron.compact.right", trimmed: trimmed, height: height).offset(x: endX)

            // Playhead.
            Capsule()
                .fill(.white)
                .frame(width: mark, height: frameHeight + mark)
                .shadow(radius: 1)
                .offset(x: x(model.currentTime) - mark / 2, y: inset - mark / 2)
                .allowsHitTesting(false)

            handleHitArea(.start, centerX: startX - handle / 2, height: height, track: track, duration: duration)
            handleHitArea(.end, centerX: endX + handle / 2, height: height, track: track, duration: duration)
        }
        .frame(width: size.width, height: height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
    }

    @ViewBuilder
    private func frames(track: CGFloat, height: CGFloat) -> some View {
        if model.frames.isEmpty {
            Rectangle().fill(.quinary)
        } else {
            let count = CGFloat(model.frames.count)
            HStack(spacing: 0) {
                ForEach(model.frames.indices, id: \.self) { index in
                    Image(decorative: model.frames[index], scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: track / count, height: height)
                        .clipped()
                }
            }
        }
    }

    private func chevron(_ name: String, trimmed: Bool, height: CGFloat) -> some View {
        Image(systemName: name)
            .font(.title2.bold())
            .foregroundStyle(trimmed ? Color.black : Color.white)
            .frame(width: Self.handleWidth, height: height)
            .allowsHitTesting(false)
    }

    /// A grab area twice as wide as the handle itself, so it is easy to hit.
    private func handleHitArea(_ handle: VideoEditorModel.Handle, centerX: CGFloat, height: CGFloat,
                               track: CGFloat, duration: Double) -> some View {
        let grab = Metrics.Editor.Gesture.handleGrab
        let isStart = handle == .start
        let time = isStart ? model.trim.start : model.trim.end
        return Color.clear
            .frame(width: grab, height: height)
            .contentShape(Rectangle())
            .offset(x: centerX - grab / 2)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            model.beginHandleDrag()
                        }
                        model.dragHandle(handle, by: Double(value.translation.width / track) * duration)
                    }
                    .onEnded { _ in
                        isDragging = false
                        model.endHandleDrag()
                    }
            )
            .accessibilityElement()
            .accessibilityLabel(isStart ? "Start of Trim" : "End of Trim")
            .accessibilityValue(ViewerFormat.duration(time.rounded()))
            .accessibilityAdjustableAction { direction in
                // One frame of the strip per step.
                let step = duration / Double(VideoEditorModel.frameCount)
                model.nudge(handle, by: direction == .increment ? step : -step)
            }
    }

    private func scrubGesture(track: CGFloat, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let fraction = Double((value.location.x - Self.handleWidth) / track)
                model.scrub(to: fraction * duration)
            }
    }
}

/// The trim frame: a thick handle at each end joined by bars along the top and bottom.
private nonisolated struct TrimFrame: Shape {
    let handleWidth: CGFloat
    let bar: CGFloat
    let corner: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let corner = CGSize(width: corner, height: corner)
        path.addRoundedRect(in: CGRect(x: rect.minX, y: rect.minY, width: handleWidth, height: rect.height),
                            cornerSize: corner, style: .continuous)
        path.addRoundedRect(in: CGRect(x: rect.maxX - handleWidth, y: rect.minY, width: handleWidth, height: rect.height),
                            cornerSize: corner, style: .continuous)
        let inner = max(rect.width - 2 * handleWidth + 2, 0)
        path.addRect(CGRect(x: rect.minX + handleWidth - 1, y: rect.minY, width: inner, height: bar))
        path.addRect(CGRect(x: rect.minX + handleWidth - 1, y: rect.maxY - bar, width: inner, height: bar))
        return path
    }
}
