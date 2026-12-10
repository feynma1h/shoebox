import SwiftUI

/// Photos' video editor: Video (trim the clip, mute its sound), Adjust, Filters and
/// Crop, with the photo editor's tools working on the frame at the playhead and the
/// player showing the edit live. Done stores the recipe (see `EditStore`); the viewer
/// then plays the edited video. As in Photos, the Video tab has a mute button beside
/// the cancel button, and the other tabs the Undo / Redo capsule.
struct VideoEditorView: View {
    let item: MediaItem
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @State private var model: VideoEditorModel
    @State private var confirmingDiscard = false
    @State private var confirmingRevert = false
    @State private var showsAspects = false
    @State private var isSavingCopy = false
    @State private var saveCopyError: String?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var width: CGFloat = 0
    /// The frame over nearly the whole screen (the iPad side layout's expand button).
    @State private var isExpanded = false
    #endif

    init(item: MediaItem, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _model = State(initialValue: VideoEditorModel(item: item))
    }

    private var editor: EditorModel { model.editor }

    var body: some View {
        content
            .task {
                await model.load(library: library)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                #endif
            }
            .onDisappear { model.teardown() }
            #if os(macOS)
            .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { onClose() }
                Button("Keep Editing", role: .cancel) {}
            }
            #endif
            .confirmationDialog("Revert to Original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) {
                    model.revertToOriginal()
                    onClose()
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
            ZStack {
                EditorStyle.background.ignoresSafeArea()
                ContentUnavailableView {
                    Label("Can’t Edit", systemImage: "video.badge.exclamationmark")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Close") { onClose() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                }
            }
        } else {
            #if os(macOS)
            macLayout
            #else
            phoneLayout
            #endif
        }
    }

    // MARK: Shared pieces

    /// The video, or in Adjust, Filters and Crop the edited frame at the playhead (the
    /// video shows again while it plays or is scrubbed). The player sits exactly over the
    /// crop of the frame, so either can show without the picture moving, and going into
    /// or out of Crop zooms the frame as in the photo editor.
    private var stage: some View {
        stage(insets: Self.stageInsets(model.tab), scrubberOverFrame: false)
    }

    /// `scrubberOverFrame`: Adjust and Filters' scrubber sits at the bottom of the frame
    /// (iPad layouts) rather than at the bottom of the stage, but at least `clearOfBottom`
    /// above the stage's bottom (clear of controls floating over an expanded frame).
    private func stage(insets: (normal: EdgeInsets, crop: EdgeInsets), scrubberOverFrame: Bool,
                       clearOfBottom: CGFloat = 0) -> some View {
        let cropping = model.tab == .crop
        let showsScrubber = model.tab == .adjust || model.tab == .filters
        return GeometryReader { geometry in
            let container = CGRect(origin: .zero, size: geometry.size)
            let videoRect = editor.displayed.map {
                EditorCanvasLayout(imageSize: CGSize(width: $0.image.width, height: $0.image.height), crop: $0.crop,
                                   in: container, insets: cropping ? insets.crop : insets.normal).cropRect
            } ?? EditorCanvasLayout(imageSize: videoSize ?? geometry.size, crop: editor.recipe.crop ?? .full,
                                    in: container, insets: cropping ? insets.crop : insets.normal).cropRect
            ZStack(alignment: .topLeading) {
                EditorCanvas(model: editor, insets: insets.normal, cropInsets: insets.crop)
                    .opacity(model.showsFrame ? 1 : 0)
                    .allowsHitTesting(model.showsFrame)
                playerView
                    .frame(width: videoRect.width, height: videoRect.height)
                    .position(x: videoRect.midX, y: videoRect.midY)
                    .opacity(model.showsFrame ? 0 : 1)
                    .allowsHitTesting(!model.showsFrame)
                if scrubberOverFrame, showsScrubber {
                    let area = CGRect(x: videoRect.minX, y: videoRect.minY, width: videoRect.width,
                                      height: max(min(videoRect.maxY, container.maxY - clearOfBottom) - videoRect.minY, 0))
                    VideoInlineScrubber(model: model)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 26)
                        .frame(width: area.width, height: area.height, alignment: .bottom)
                        .position(x: area.midX, y: area.midY)
                        .disabled(model.state != .ready)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.15), value: model.showsFrame)
        }
        .overlay(alignment: .bottom) {
            if !scrubberOverFrame, showsScrubber {
                VideoInlineScrubber(model: model)
                    .padding(.horizontal, 16)
                    .padding(.bottom, Self.scrubberBottom)
                    .disabled(model.state != .ready)
                    .transition(.opacity)
            }
        }
    }

    /// The video's size from the library, for placing the player before the editor has
    /// its first frame (so opening straight into Crop is already zoomed).
    private var videoSize: CGSize? {
        guard let width = item.pixelWidth, let height = item.pixelHeight, width > 0, height > 0 else { return nil }
        return CGSize(width: width, height: height)
    }

    /// The scrubber over the bottom of the frame, clear of the panel that lies over the
    /// stage's bottom on iPhone.
    private static var scrubberBottom: CGFloat {
        #if os(iOS)
        10 + EditorLayout.phonePanelOverlap
        #else
        10
        #endif
    }

    #if os(iOS)
    /// Photos (iPhone): the trim bar in the band the other tabs' tool buttons and filter tiles
    /// use, centred 79.5 pt above the panel's bottom.
    private static let phoneTrimBarBottom: CGFloat = 79.5 - VideoTrimBar.height / 2
    #endif

    /// Room around the frame outside Crop and in Crop.
    private static func stageInsets(_ tab: VideoEditorModel.Tab) -> (normal: EdgeInsets, crop: EdgeInsets) {
        #if os(macOS)
        tab == .video ? (EdgeInsets(top: 12, leading: 0, bottom: 12, trailing: 0), EditorLayout.macCropInsets)
            : (EditorLayout.macInsets, EditorLayout.macCropInsets)
        #else
        (EditorLayout.phoneInsets, EditorLayout.phoneCropInsets)
        #endif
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

    /// Photos on iPhone shows no caption over the trim bar, trimmed or not; the caption keeps its
    /// room so the panel stays the same height.
    private var captionHidden: Bool {
        #if os(iOS)
        // iPad windows with the iPad top bar show the trimmed length once trimmed.
        !usesPadTopBar || !model.isTrimmed
        #else
        false
        #endif
    }

    /// Under the video in the Video tab: room for the trimmed length (shown on iPad only), then the trim bar.
    private var videoControls: some View {
        VStack(spacing: 10) {
            // On iPad the top bar already names the tab; the length shows once trimmed. iPhone shows none.
            Text(model.isTrimmed ? "TRIMMED  \(ViewerFormat.duration(model.trim.length.rounded()))" : "VIDEO")
                .font(.footnote.weight(.semibold).monospacedDigit())
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .opacity(captionHidden ? 0 : 1)
                .accessibilityHidden(captionHidden)
            VideoTrimBar(model: model)
                .disabled(model.state != .ready)
        }
        .padding(.horizontal, 16)
    }

    /// Mute is an edit (Photos removes the sound from the edited video), so it can be undone.
    private var muteButton: some View {
        Button(model.isMuted ? "Unmute" : "Mute",
               systemImage: model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
               action: model.toggleMute)
            .labelStyle(.iconOnly)
            .contentTransition(.symbolEffect(.replace))
            .disabled(model.state != .ready)
            .help(model.isMuted ? "Put the sound back" : "Remove the sound")
    }

    /// ⌘Z / ⇧⌘Z where no Undo button shows (the Video tab).
    private var undoShortcuts: some View {
        ZStack {
            Button("Undo", action: model.undo).keyboardShortcut("z", modifiers: .command).disabled(!model.canUndo)
            Button("Redo", action: model.redo).keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func cancel() {
        if model.hasChanges { confirmingDiscard = true } else { onClose() }
    }

    private func done() {
        model.commit()
        onClose()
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
                onClose()
            } catch {
                saveCopyError = error.localizedDescription
            }
        }
    }

    // MARK: iPhone and iPad

    #if os(iOS)
    private var phoneLayout: some View {
        NavigationStack {
            Group {
                if usesSideLayout {
                    sideContent
                } else if usesPadTopBar {
                    padBottomContent
                } else {
                    phoneContent
                }
            }
            .toolbar { toolbar }
            .navigationBarTitleDisplayMode(.inline)
        }
        .statusBarHidden(EditorLayout.hidesStatusBar)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var usesSideLayout: Bool {
        EditorLayout.usesSideLayout(width: width, sizeClass: sizeClass)
    }

    private var usesPadTopBar: Bool {
        EditorLayout.usesPadTopBar(width: width, isPad: EditorLayout.isPad)
    }

    /// An iPad window between the iPhone layout and the side layout: the iPhone's
    /// arrangement under the iPad top bar, with expand (as Photos has it there).
    private var padBottomContent: some View {
        EditorPadBottomLayout(cropping: model.tab == .crop && !editor.isDraggingCrop, isExpanded: isExpanded) { insets, cropInsets, controlsTop in
            stage(insets: (insets, cropInsets), scrubberOverFrame: true, clearOfBottom: controlsTop)
        } top: {
            if model.tab == .crop {
                EditorLayout.cropToolbar(CropToolbar(model: editor, showsAspects: $showsAspects))
            }
        } controls: {
            VStack(spacing: 0) {
                phoneTools
                EditorModeTabs(modes: VideoEditorModel.Tab.allCases, selection: $model.tab,
                               title: { $0.title }, symbol: { $0.symbol })
                    .padding(.top, 8)
                    .padding(.bottom, 6)
            }
        }
    }

    /// Full-width iPad: the frame centred on the screen (the same in every tab but Crop),
    /// the mode rail at the leading edge, the tab's controls at the trailing edge and the
    /// trim bar along the bottom of the Video tab (as Photos has it there).
    private var sideContent: some View {
        EditorSideLayout(cropping: model.tab == .crop && !editor.isDraggingCrop) {
            stage(insets: (EditorLayout.sideInsets(expanded: isExpanded), EditorLayout.sideCropInsets),
                  scrubberOverFrame: true)
        } rail: {
            EditorModeRail(modes: VideoEditorModel.Tab.allCases, selection: $model.tab,
                           title: { $0.title }, symbol: { $0.symbol })
        } controls: {
            Group {
                switch model.tab {
                case .video: EmptyView()
                case .adjust: AdjustToolColumn(model: editor)
                case .filters: FilterColumn(model: editor)
                case .crop: CropSideControls(model: editor)
                }
            }
            .transition(.opacity)
            .disabled(editor.state != .ready)
        } bottom: {
            Group {
                if model.tab == .video {
                    videoControls
                        .frame(width: EditorLayout.sideTrimBarWidth + 32)
                        .padding(.bottom, EditorLayout.sideTrimBarBottom)
                } else if model.tab == .crop, showsAspects {
                    CropAspectRow(model: editor)
                        .padding(.bottom, EditorLayout.sideAspectRowBottom)
                        .disabled(editor.state != .ready)
                }
            }
            .transition(.opacity)
        }
    }

    private var phoneContent: some View {
        VStack(spacing: 0) {
            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if model.tab == .crop {
                        EditorLayout.cropToolbar(CropToolbar(model: editor, showsAspects: $showsAspects))
                    }
                }
            phoneTools
                // The stage reaches under the top of the panel, as in Photos.
                .padding(.top, -EditorLayout.phonePanelOverlap)
            EditorModeTabs(modes: VideoEditorModel.Tab.allCases, selection: $model.tab,
                           title: { $0.title }, symbol: { $0.symbol })
                .padding(.top, 8)
                .padding(.bottom, EditorLayout.phoneTabsBottom)
        }
        .background(EditorStyle.page(cropping: model.tab == .crop && !editor.isDraggingCrop).ignoresSafeArea())
        .statusBarHidden(EditorLayout.hidesStatusBar)
    }

    /// The tab's controls under the picture.
    private var phoneTools: some View {
        Group {
            switch model.tab {
            case .video: videoControls
            case .adjust: AdjustToolDial(model: editor)
            case .filters: FilterStrip(model: editor)
            case .crop: CropBottomControls(model: editor, showsAspects: showsAspects)
            }
        }
        .padding(.bottom, model.tab == .video ? Self.phoneTrimBarBottom : EditorLayout.phoneRulerBottom)
        .frame(height: EditorLayout.phonePanelHeight, alignment: .bottom)
        .disabled(model.tab != .video && editor.state != .ready)
    }

    private var toolbar: some ToolbarContent {
        // In the side layout Crop's flip and rotate take Undo / Redo's place, the aspect
        // ratio takes expand's, and the title gives way to RESET.
        // In narrower iPad windows expand shows outside Crop; in the narrowest, the
        // iPhone's bar (no title, no expand).
        let side = usesSideLayout
        let padBar = usesPadTopBar
        let cropping = side && model.tab == .crop
        let expanded = isExpanded && model.tab != .crop
        return EditorToolbar(title: model.tab.title, hasChanges: model.hasChanges,
                             canFinish: model.state == .ready && !isSavingCopy, isSaving: isSavingCopy,
                             close: onClose, done: done, titleSlot: padBar,
                             showsTrailing: side || (padBar && model.tab != .crop), showsTitle: !cropping && !expanded,
                             reset: cropping && editor.hasGeometryChanges ? { withAnimation(.snappy) { editor.resetGeometry() } } : nil) {
            // Mute in the Video tab, Undo / Redo in the others (⌘Z works in every tab).
            if model.tab == .video {
                muteButton
                    .background { undoShortcuts }
            } else if cropping {
                EditorCropTopBarTools(model: editor)
                    .background { undoShortcuts }
            } else {
                Button("Undo", systemImage: "arrow.uturn.backward", action: model.undo)
                    .disabled(!model.canUndo || model.state != .ready)
                    .keyboardShortcut("z", modifiers: .command)
                Button("Redo", systemImage: "arrow.uturn.forward", action: model.redo)
                    .disabled(!model.canRedo || model.state != .ready)
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        } trailing: {
            EditorSideTrailingTool(isCropping: cropping, showsAspects: $showsAspects, isExpanded: $isExpanded)
        } more: {
            Button("Save as Copy", systemImage: "plus.square.on.square", action: saveCopy)
                .disabled(!canSaveCopy)
            if model.canRevert {
                Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                    confirmingRevert = true
                }
            }
        }
    }
    #endif

    // MARK: Mac

    #if os(macOS)
    private var macLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                if model.canRevert {
                    Button("Revert to Original") { confirmingRevert = true }
                }
                if model.tab == .video {
                    muteButton
                        .buttonStyle(.bordered)
                        .background { undoShortcuts }
                } else {
                    EditorUndoControls(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                        .disabled(model.state != .ready)
                }
                Spacer()
                Picker("Mode", selection: $model.tab.animation(.snappy)) {
                    ForEach(VideoEditorModel.Tab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                Button(isSavingCopy ? "Saving…" : "Save as Copy", action: saveCopy)
                    .disabled(!canSaveCopy)
                Button("Done", action: done)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(.yellow)
                    .foregroundStyle(.black)
                    .disabled(model.state != .ready || isSavingCopy)
            }
            .controlSize(.large)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            Divider()
            if model.tab == .video {
                VStack(spacing: 0) {
                    stage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    videoControls
                        .frame(maxWidth: 900)
                        .padding(.bottom, 20)
                }
                .background(EditorStyle.background)
            } else {
                HStack(spacing: 0) {
                    stage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(EditorStyle.page(cropping: model.tab == .crop && !editor.isDraggingCrop))
                    Divider()
                    MacEditorSidebar(model: editor)
                        .frame(width: 290)
                        .disabled(editor.state != .ready)
                }
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }
    #endif
}

/// Photos' small transport over the frame in Adjust and Filters: play / pause and a
/// scrubber over the kept part, with the time played and the length under it.
struct VideoInlineScrubber: View {
    @Bindable var model: VideoEditorModel

    var body: some View {
        let trim = model.trim
        let fraction = trim.length > 0 ? min(max((model.currentTime - trim.start) / trim.length, 0), 1) : 0
        HStack(alignment: .top, spacing: 12) {
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .frame(width: 32, height: 24)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.black.opacity(0.35))
                        Capsule().fill(.white)
                            .frame(width: max(6, geometry.size.width * fraction))
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                let x = min(max(drag.location.x / max(geometry.size.width, 1), 0), 1)
                                model.scrub(to: trim.start + x * trim.length)
                            }
                            .onEnded { _ in model.endScrub() }
                    )
                }
                .frame(height: 8)
                .padding(.top, 8)
                HStack {
                    Text(Self.clock(model.currentTime - trim.start))
                    Spacer()
                    Text(Self.clock(trim.length))
                }
                .font(.caption.monospacedDigit())
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.45), radius: 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Playback")
        .accessibilityValue(Text("\(Self.clock(model.currentTime - trim.start)) of \(Self.clock(trim.length))"))
        .accessibilityAction(named: model.isPlaying ? "Pause" : "Play") { model.togglePlay() }
    }

    /// "00:04", as Photos shows it.
    static func clock(_ seconds: Double) -> String {
        let whole = Int(max(seconds, 0).rounded(.down))
        return String(format: "%02d:%02d", whole / 60, whole % 60)
    }
}

/// Photos' trim bar: a grey rounded bar with the play button at its left and a strip of
/// frames. A handle at each end of the kept part (grey with white chevrons until the video
/// is trimmed, then a yellow frame with dark chevrons); outside it the frames are dimmed;
/// a white line marks the playhead.
struct VideoTrimBar: View {
    @Bindable var model: VideoEditorModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false

    private static let handleWidth: CGFloat = 18
    static let height: CGFloat = 56
    private static let inset: CGFloat = 5
    private static let space = "trimStrip"

    var body: some View {
        HStack(spacing: 0) {
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .foregroundStyle(.white)
            .frame(width: 50, height: Self.height)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            Rectangle()
                .fill(EditorStyle.background)
                .frame(width: 2, height: Self.height)
            GeometryReader { geometry in
                strip(width: geometry.size.width)
            }
            .frame(height: Self.height)
        }
        .background(EditorStyle.trimBar(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func strip(width: CGFloat) -> some View {
        let handle = Self.handleWidth, inset = Self.inset, height = Self.height
        let track = max(width - 2 * handle, 1)
        let duration = max(model.duration, 0.001)
        let x: (Double) -> CGFloat = { handle + CGFloat(min(max($0 / duration, 0), 1)) * track }
        let startX = x(model.trim.start), endX = x(model.trim.end)
        let trimmed = model.isTrimmed
        let frameHeight = height - 2 * inset

        return ZStack(alignment: .topLeading) {
            frames(track: track, height: frameHeight)
                .frame(width: track, height: frameHeight)
                .offset(x: handle, y: inset)
                .contentShape(Rectangle())
                .gesture(scrubGesture(track: track, duration: duration))

            // Outside the trim: dimmed.
            Rectangle().fill(.black.opacity(0.6))
                .frame(width: max(startX - handle, 0), height: frameHeight)
                .offset(x: handle, y: inset)
                .allowsHitTesting(false)
            Rectangle().fill(.black.opacity(0.6))
                .frame(width: max(handle + track - endX, 0), height: frameHeight)
                .offset(x: endX, y: inset)
                .allowsHitTesting(false)

            // The frame around the kept part: yellow once trimmed.
            if trimmed {
                TrimFrame(handleWidth: handle, bar: inset)
                    .fill(Color.yellow)
                    .frame(width: endX - startX + 2 * handle, height: height)
                    .offset(x: startX - handle)
                    .allowsHitTesting(false)
            }
            chevron("chevron.compact.left", trimmed: trimmed).offset(x: startX - handle)
            chevron("chevron.compact.right", trimmed: trimmed).offset(x: endX)

            // Playhead.
            Capsule()
                .fill(.white)
                .frame(width: 4, height: frameHeight + 4)
                .shadow(color: .black.opacity(0.4), radius: 1)
                .offset(x: x(model.currentTime) - 2, y: inset - 2)
                .allowsHitTesting(false)

            handleHitArea(.start, centerX: startX - handle / 2, track: track, duration: duration)
            handleHitArea(.end, centerX: endX + handle / 2, track: track, duration: duration)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
    }

    @ViewBuilder
    private func frames(track: CGFloat, height: CGFloat) -> some View {
        if model.frames.isEmpty {
            Rectangle().fill(.black.opacity(0.15))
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

    private func chevron(_ name: String, trimmed: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 22, weight: .bold))
            .foregroundStyle(trimmed ? Color.black : Color.white)
            .frame(width: Self.handleWidth, height: Self.height)
            .allowsHitTesting(false)
    }

    /// A grab area wider than the handle itself, so it is easy to hit.
    private func handleHitArea(_ handle: VideoEditorModel.Handle, centerX: CGFloat, track: CGFloat, duration: Double) -> some View {
        let grab: CGFloat = 36
        let isStart = handle == .start
        let time = isStart ? model.trim.start : model.trim.end
        return Color.clear
            .frame(width: grab, height: Self.height)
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
                let step = max(duration / 50, 0.1)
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

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let corner = CGSize(width: 6, height: 6)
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
