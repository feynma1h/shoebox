import SwiftUI

/// Where the swipe-down dismissal stands. The media follows the finger over the live
/// grid; letting go either springs it back or flies it into its grid cell.
nonisolated struct ViewerDismissalState: Equatable, Sendable {
    enum Phase: Sendable {
        /// At rest, or springing back to rest after a cancelled drag.
        case idle
        case dragging
        /// Released: the media is on its way into the grid cell.
        case flying
        /// Released with nowhere to fly to (or Reduce Motion): the viewer fades out.
        case fading
    }

    var phase = Phase.idle
    /// Finger travel since the drag was recognised.
    var translation: CGSize = .zero
    /// The point under the finger when the drag was recognised, in the pager's coordinates.
    var grab: CGPoint = .zero
    /// The media's frame at rest and the part of it on screen (they differ when zoomed
    /// in), in the pager's coordinates, measured when the drag began. Nil: derive it
    /// from the item's aspect ratio.
    var mediaRect: CGRect?
    var visibleRect: CGRect?
    /// The grid cell being flown into, in window coordinates.
    var cell: CGRect?
    /// 0 at release, 1 on the cell.
    var flightProgress: CGFloat = 0

    /// The viewer is on its way out and takes no more input.
    var isLeaving: Bool { phase == .flying || phase == .fading }
    /// The media is off its resting place (or about to be).
    var isActive: Bool { phase != .idle }
}

// MARK: - Drawing

/// Fades one part of the viewer with the distance dragged. Animatable in the distance
/// itself, so that on the way back the opacity follows the media's position along the
/// same curve as on the way down.
@Animatable
struct DismissFadeEffect: ViewModifier {
    enum Part: Sendable {
        case background, bars
        case filmstrip(fadesWithBars: Bool)
    }

    /// Downward finger travel.
    var travel: CGFloat
    /// What a released viewer has left to fade: 1 until let go, 0 once gone.
    var remaining: CGFloat
    @AnimatableIgnored var part: Part

    func body(content: Content) -> some View {
        let opacity = switch part {
        case .background: ViewerMath.dismissBackgroundOpacity(translationY: travel)
        case .bars: ViewerMath.dismissBarOpacity(translationY: travel)
        case .filmstrip(let withBars): ViewerMath.dismissFilmstripOpacity(translationY: travel, fadesWithBars: withBars)
        }
        content.opacity(opacity * remaining)
    }
}

extension View {
    func dismissFade(_ part: DismissFadeEffect.Part, _ dismissal: ViewerDismissalState) -> some View {
        modifier(DismissFadeEffect(travel: dismissal.translation.height,
                                   remaining: dismissal.isLeaving ? 1 - dismissal.flightProgress : 1,
                                   part: part))
    }
}

/// Draws the pager where the dismissal has it: under the finger while dragged, and on
/// the way into the grid cell once let go. Animatable in the finger travel and the
/// flight progress, so springs move the media along the measured curves.
@Animatable
struct DismissPoseEffect: ViewModifier {
    var translation: CGSize
    var progress: CGFloat
    @AnimatableIgnored var grab: CGPoint
    @AnimatableIgnored var container: CGSize
    /// The media's frame at rest and the part of it on screen, in the pager's coordinates.
    @AnimatableIgnored var media: CGRect
    @AnimatableIgnored var visible: CGRect
    /// The grid cell to fly into, in the pager's coordinates. Nil until let go.
    @AnimatableIgnored var cell: CGRect?

    func body(content: Content) -> some View {
        let drag = ViewerMath.dismissDragPose(container: container, grab: grab, translation: translation)
        let flight = cell.map {
            ViewerMath.flight(media: media, visible: visible, start: drag, cell: $0, container: container, progress: progress)
        }
        let pose = flight?.pose ?? drag
        content
            // No corner radius, shadow or fade: only size and place change.
            .scaleEffect(pose.scale)
            .offset(pose.offset)
            .mask { DismissClip(rect: flight?.clip) }
    }
}

/// Clips the media to the rectangle travelling from its dragged frame to the grid cell.
/// Outside a flight it clips nothing.
private nonisolated struct DismissClip: Shape {
    var rect: CGRect?

    func path(in bounds: CGRect) -> Path {
        // Off a flight, the clip reaches a whole screen past every edge: nothing that is
        // still on screen is cut.
        Path(rect ?? bounds.insetBy(dx: -bounds.width, dy: -bounds.height))
    }
}

#if os(iOS)
/// What the presenter offers a viewer that closes itself: where the current item's
/// grid cell is, and a way to take the viewer off screen without any animation.
struct ViewerDismissDestination {
    /// Frame of the current item's grid cell in window coordinates, if it is laid out.
    var cellFrame: () -> CGRect? = { nil }
    /// Removes the viewer at once. Nil: only the animated close is available.
    var removeImmediately: (() -> Void)?
}

extension EnvironmentValues {
    @Entry var viewerDismissDestination = ViewerDismissDestination()
}

extension ViewerModel {
    /// The flight into the cell and the return of a cancelled drag: the system's smooth
    /// spring (no bounce), carrying on at the speed the finger left with.
    static var releaseSpring: Spring {
        let smooth = Spring.smooth
        return Spring(duration: smooth.duration * DebugHooks.slowFactor, bounce: smooth.bounce)
    }

    func beginDismissDrag(grab: CGPoint, mediaRect: CGRect?, visibleRect: CGRect?) {
        guard !dismissal.isLeaving else { return }
        // Grabbed again while still springing back from a cancelled drag: ease into
        // the finger's position, until the spring-back would have settled, instead of
        // snapping to it.
        blendDragUntil = Date.now < settledAt ? settledAt : .distantPast
        dismissal.phase = .dragging
        dismissal.grab = grab
        dismissal.mediaRect = mediaRect
        dismissal.visibleRect = visibleRect
        dismissal.cell = nil
        dismissal.flightProgress = 0
        updateDismissDrag(translation: .zero)
        DebugHooks.trace("dismiss begin grab=\(grab) media=\(String(describing: mediaRect)) visible=\(String(describing: visibleRect))")
    }

    func updateDismissDrag(translation: CGSize) {
        guard dismissal.phase == .dragging else { return }
        if Date.now < blendDragUntil {
            withAnimation(.interactiveSpring) { dismissal.translation = translation }
        } else {
            dismissal.translation = translation
        }
    }

    /// Puts everything back where it was before the drag.
    func cancelDismissDrag(velocity: CGPoint = .zero) {
        guard dismissal.phase == .dragging else { return }
        DebugHooks.trace("dismiss cancel translation=\(dismissal.translation) velocity=\(velocity)")
        settledAt = Date.now.addingTimeInterval(Self.releaseSpring.settlingDuration)
        let from = CGPoint(x: dismissal.translation.width, y: dismissal.translation.height)
        let initialVelocity = ViewerMath.flightInitialVelocity(from: from, to: .zero, velocity: velocity)
        withAnimation(.interpolatingSpring(Self.releaseSpring, initialVelocity: initialVelocity)) {
            dismissal.phase = .idle
            dismissal.translation = .zero
        }
    }

    /// Closes the viewer from wherever the drag left the media.
    /// - Parameters:
    ///   - velocity: the finger's velocity at release, points per second.
    ///   - stage: the pager's frame in window coordinates.
    ///   - fallbackMedia: the media's resting frame in the pager when none was measured.
    ///   - cell: the current item's grid cell in window coordinates, if known.
    ///   - reduceMotion: fade instead of flying.
    ///   - remove: takes the viewer off screen, without animation.
    func commitDismissDrag(velocity: CGPoint, stage: CGRect, fallbackMedia: CGRect, cell: CGRect?,
                           reduceMotion: Bool, remove: @escaping () -> Void) {
        guard dismissal.phase == .dragging else { return }
        DebugHooks.trace("dismiss commit translation=\(dismissal.translation) velocity=\(velocity) cell=\(String(describing: cell)) stage=\(stage) reduceMotion=\(reduceMotion)")
        var didRemove = false
        let finish = {
            guard !didRemove else { return }
            didRemove = true
            DebugHooks.trace("dismiss remove")
            remove()
        }
        // Whatever happens to the animation (app suspended, view torn down), the viewer
        // must not be left half-dismissed over the grid: twice the time the spring takes
        // to settle is plenty.
        Task {
            try? await Task.sleep(for: .seconds(Self.releaseSpring.settlingDuration * 2))
            finish()
        }

        guard !reduceMotion, let cell, ViewerMath.isFlightTarget(cell, in: stage) else {
            withAnimation(.spring(Self.releaseSpring), completionCriteria: .logicallyComplete) {
                dismissal.phase = .fading
                dismissal.flightProgress = 1
            } completion: {
                finish()
            }
            return
        }

        let media = dismissal.mediaRect ?? fallbackMedia
        let start = ViewerMath.dismissDragPose(container: stage.size, grab: dismissal.grab, translation: dismissal.translation)
        let from = start.apply(to: media, container: stage.size)
        let local = cell.offsetBy(dx: -stage.minX, dy: -stage.minY)
        let initialVelocity = ViewerMath.flightInitialVelocity(
            from: CGPoint(x: from.midX, y: from.midY), to: CGPoint(x: local.midX, y: local.midY), velocity: velocity)

        // The flying state at progress 0 draws exactly what the drag left on screen, so
        // animating into it only animates the progress.
        withAnimation(.interpolatingSpring(Self.releaseSpring, initialVelocity: initialVelocity),
                      completionCriteria: .logicallyComplete) {
            dismissal.cell = cell
            dismissal.phase = .flying
            dismissal.flightProgress = 1
        } completion: {
            finish()
        }
    }
}
#endif
