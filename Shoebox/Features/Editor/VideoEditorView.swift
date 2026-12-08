import SwiftUI

/// Photos' video editor, trim only: the video with play / pause, and under it a
/// strip of frames with yellow start and end handles and a playhead. Done stores
/// the trim as the video's recipe (see `EditStore`); the viewer then plays only
/// that part. Colour, filters and crop of videos are not offered.
struct VideoEditorView: View {
    let item: MediaItem
    let onClose: () -> Void

    @Environment(Library.self) private var library
    @State private var model: VideoTrimModel
    @State private var confirmingDiscard = false
    @State private var confirmingRevert = false
    @State private var isSavingCopy = false
    @State private var saveCopyError: String?

    init(item: MediaItem, onClose: @escaping () -> Void) {
        self.item = item
        self.onClose = onClose
        _model = State(initialValue: VideoTrimModel(item: item))
    }

    var body: some View {
        content
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .task {
                await model.load(library: library)
                #if DEBUG
                EditorDebugLaunch.configure(model)
                #endif
            }
            .onDisappear { model.teardown() }
            .confirmationDialog("Discard changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
                Button("Discard Changes", role: .destructive) { onClose() }
                Button("Keep Editing", role: .cancel) {}
            }
            .confirmationDialog("Revert to Original?", isPresented: $confirmingRevert, titleVisibility: .visible) {
                Button("Revert to Original", role: .destructive) {
                    model.revertToOriginal()
                    onClose()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The trim of this video will be removed. The file on the drive was never changed.")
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
                Color.black.ignoresSafeArea()
                ContentUnavailableView {
                    Label("Can’t Edit", systemImage: "video.badge.exclamationmark")
                } description: {
                    Text(reason)
                } actions: {
                    Button("Close") { onClose() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.cancelAction)
                }
                .foregroundStyle(.white)
            }
        } else {
            layout
        }
    }

    private var layout: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            phoneTopBar
                .padding(.horizontal, 16)
                .padding(.top, 4)
            #else
            macTopBar
            Divider()
            #endif
            video
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 10) {
                lengthLabel
                VideoTrimBar(model: model)
                    .disabled(model.state != .ready)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 20)
            #if os(macOS)
            .frame(maxWidth: 900)
            #endif
        }
        .background(Color.black.ignoresSafeArea())
        #if os(iOS)
        .statusBarHidden()
        #else
        .frame(minWidth: 760, minHeight: 520)
        #endif
    }

    private var video: some View {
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

    /// "VIDEO", or the trimmed length while trimmed.
    private var lengthLabel: some View {
        Text(model.isTrimmed ? "TRIMMED  \(ViewerFormat.duration(model.trim.length.rounded()))" : "VIDEO")
            .font(.footnote.weight(.semibold).monospacedDigit())
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.85))
    }

    private func cancel() {
        if model.hasChanges { confirmingDiscard = true } else { onClose() }
    }

    private func done() {
        model.commit()
        onClose()
    }

    /// Save as Copy is possible once the video is trimmed and the drive can be written to.
    private var canSaveCopy: Bool {
        model.isTrimmed && !isSavingCopy && library.writeAccess(for: item.sourceID).isAllowed
    }

    /// Exports the trimmed part next to the original as a new file, then closes without
    /// changing the original's own trim.
    private func saveCopy() {
        isSavingCopy = true
        model.pause()
        let trim = model.trim
        Task {
            defer { isSavingCopy = false }
            do {
                try await library.saveTrimmedCopy(of: item, trim: trim)
                onClose()
            } catch {
                saveCopyError = error.localizedDescription
            }
        }
    }

    #if os(iOS)
    private var phoneTopBar: some View {
        HStack(spacing: 12) {
            Button("Cancel", systemImage: "xmark", action: cancel)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
            EditorUndoControls(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                .disabled(model.state != .ready)
            Spacer()
            Menu {
                Button("Save as Copy", systemImage: "plus.square.on.square", action: saveCopy)
                    .disabled(!canSaveCopy)
                if model.canRevert {
                    Button("Revert to Original", systemImage: "arrow.uturn.backward", role: .destructive) {
                        confirmingRevert = true
                    }
                }
            } label: {
                Image(systemName: isSavingCopy ? "hourglass" : "ellipsis")
                    .frame(width: 22, height: 22)
            }
            .accessibilityLabel("More")
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            Button("Done", systemImage: "checkmark", action: done)
                .labelStyle(.iconOnly)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .tint(model.hasChanges ? .yellow : .gray)
                .disabled(model.state != .ready || isSavingCopy)
        }
    }
    #else
    private var macTopBar: some View {
        HStack(spacing: 12) {
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
            if model.canRevert {
                Button("Revert to Original") { confirmingRevert = true }
            }
            EditorUndoControls(canUndo: model.canUndo, canRedo: model.canRedo, undo: model.undo, redo: model.redo)
                .disabled(model.state != .ready)
            Spacer()
            Text("Trim")
                .font(.headline)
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
        .background(.background.secondary)
    }
    #endif
}

/// The play button and the strip of frames: yellow handles mark the start and end of
/// the trim (the parts outside are dimmed), a white line marks the playhead.
struct VideoTrimBar: View {
    @Bindable var model: VideoTrimModel

    private static let handleWidth: CGFloat = 16
    private static let height: CGFloat = 52

    var body: some View {
        HStack(spacing: 10) {
            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                model.togglePlay()
            }
            .labelStyle(.iconOnly)
            .font(.title3)
            .foregroundStyle(.white)
            .frame(width: 44, height: Self.height)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            GeometryReader { geometry in
                strip(width: geometry.size.width)
            }
            .frame(height: Self.height)
        }
    }

    private func strip(width: CGFloat) -> some View {
        let handle = Self.handleWidth
        let track = max(width - 2 * handle, 1)
        let duration = max(model.duration, 0.001)
        let x: (Double) -> CGFloat = { handle + CGFloat(min(max($0 / duration, 0), 1)) * track }
        let startX = x(model.trim.start), endX = x(model.trim.end)
        let height = Self.height

        return ZStack(alignment: .topLeading) {
            frames(track: track)
                .frame(width: track, height: height - 8)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .offset(x: handle, y: 4)
                .contentShape(Rectangle())
                .gesture(scrubGesture(track: track, duration: duration))

            // Outside the trim: dimmed.
            Rectangle().fill(.black.opacity(0.6))
                .frame(width: max(startX - handle, 0), height: height - 8)
                .offset(x: handle, y: 4)
                .allowsHitTesting(false)
            Rectangle().fill(.black.opacity(0.6))
                .frame(width: max(handle + track - endX, 0), height: height - 8)
                .offset(x: endX, y: 4)
                .allowsHitTesting(false)

            // The yellow frame around the kept part.
            TrimFrame(handleWidth: handle)
                .fill(Color.yellow)
                .frame(width: endX - startX + 2 * handle, height: height)
                .offset(x: startX - handle)
                .allowsHitTesting(false)
            chevron("chevron.compact.left").offset(x: startX - handle)
            chevron("chevron.compact.right").offset(x: endX)

            // Playhead.
            Capsule()
                .fill(.white)
                .frame(width: 3, height: height + 6)
                .shadow(color: .black.opacity(0.5), radius: 1)
                .offset(x: x(model.currentTime) - 1.5, y: -3)
                .allowsHitTesting(false)

            handleHitArea(.start, centerX: startX - handle / 2, track: track, duration: duration)
            handleHitArea(.end, centerX: endX + handle / 2, track: track, duration: duration)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .coordinateSpace(.named(Self.space))
    }

    private static let space = "trimStrip"

    @ViewBuilder
    private func frames(track: CGFloat) -> some View {
        if model.frames.isEmpty {
            Rectangle().fill(.white.opacity(0.12))
        } else {
            let count = CGFloat(model.frames.count)
            HStack(spacing: 0) {
                ForEach(model.frames.indices, id: \.self) { index in
                    Image(decorative: model.frames[index], scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: track / count, height: Self.height - 8)
                        .clipped()
                }
            }
        }
    }

    private func chevron(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(.black)
            .frame(width: Self.handleWidth, height: Self.height)
            .allowsHitTesting(false)
    }

    /// A grab area wider than the handle itself, so it is easy to hit.
    private func handleHitArea(_ handle: VideoTrimModel.Handle, centerX: CGFloat, track: CGFloat, duration: Double) -> some View {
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
                        if !isDragging { isDragging = true; model.beginHandleDrag() }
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

    @State private var isDragging = false

    private func scrubGesture(track: CGFloat, duration: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let fraction = Double((value.location.x - Self.handleWidth) / track)
                model.scrub(to: fraction * duration)
            }
    }
}

/// The trim frame: a thick handle at each end joined by thin top and bottom bars.
private nonisolated struct TrimFrame: Shape {
    let handleWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let bar: CGFloat = 3
        path.addRoundedRect(in: CGRect(x: rect.minX, y: rect.minY, width: handleWidth, height: rect.height),
                            cornerSize: CGSize(width: 5, height: 5), style: .continuous)
        path.addRoundedRect(in: CGRect(x: rect.maxX - handleWidth, y: rect.minY, width: handleWidth, height: rect.height),
                            cornerSize: CGSize(width: 5, height: 5), style: .continuous)
        path.addRect(CGRect(x: rect.minX + handleWidth - 1, y: rect.minY, width: max(rect.width - 2 * handleWidth + 2, 0), height: bar))
        path.addRect(CGRect(x: rect.minX + handleWidth - 1, y: rect.maxY - bar, width: max(rect.width - 2 * handleWidth + 2, 0), height: bar))
        return path
    }
}
