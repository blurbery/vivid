#if os(tvOS)
import SwiftUI
import UIKit

/// A playlist's or Favourites' guide on Apple TV: one focus target over the
/// drawn guide, as `TVLiveGuide` is for Vivid's own channels.
///
/// Nothing inside it can take focus. The focus engine sees a single button,
/// and every direction, press and hold goes to `TVLivePlaylists`, which moves
/// the one box. See "Composite Focus Control" in `docs/apple-tv-focus.md`.
struct TVLivePlaylistGuide: View {
    let side: TVLivePlaylists
    /// The guide has the remote.
    let isFocused: Bool

    @State private var remote = TVLiveRemote()

    var body: some View {
        Button(action: side.select) {
            TVLivePlaylistCanvasHost(canvas: side.feed.canvas)
        }
        .buttonStyle(Plain())
        .focusEffectDisabled()
        // Only a swipe's move commands step. An arrow press has stepped
        // already, as its button went down.
        .onMoveCommand { direction in
            if remote.isSwipe(direction) { side.move(direction, isSwipe: true) }
        }
        .onExitCommand { side.back() }
        .onPlayPauseCommand { side.playPause() }
        // A press plays and a hold shows the channel's menu. The hold wins
        // while the button is still down, so its release never also plays.
        .highPriorityGesture(LongPressGesture(minimumDuration: TVLiveGuide.holdDuration).onEnded { _ in side.hold() })
        .background {
            TVLivePlaylistPresses(isActive: isFocused, watchesSelect: side.isEditingOrder, remote: remote,
                                  onStep: { side.move($0, repeats: $1) },
                                  onSelect: { side.editOrder($0 ? .selectDown : .selectUp) })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .accessibilityLabel(Text("Live Guide", comment: "Accessibility name of the channel guide on the Live page"))
        .accessibilityAction(named: Text("Channel Options", comment: "Accessibility action that opens a Live channel's menu")) {
            side.hold()
        }
    }

    /// The label alone: the guide never shrinks or dims under a press.
    private struct Plain: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }
}

/// Puts the feed's drawn guide on the page.
private struct TVLivePlaylistCanvasHost: UIViewRepresentable {
    let canvas: LivePlaylistGuideCanvas

    func makeUIView(context: Context) -> UIView {
        let host = UIView()
        host.isUserInteractionEnabled = false
        attach(to: host)
        return host
    }

    func updateUIView(_ host: UIView, context: Context) {
        if canvas.superview !== host { attach(to: host) }
    }

    private func attach(to host: UIView) {
        canvas.frame = host.bounds
        canvas.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(canvas)
    }
}

/// Steps the guide as an arrow goes down and keeps it moving while the arrow
/// is held, counting the repeats so a long list can gather speed. While the
/// order is being edited it also says when Select goes down and comes up,
/// which is what lets a channel be held, moved and let go.
///
/// Both are watched from the window with recognisers that never recognise,
/// so they take nothing from the focused button. Edit Sidebar's list hears the
/// remote the same way.
struct TVLivePlaylistPresses: UIViewRepresentable {
    var isActive: Bool
    var watchesSelect: Bool
    let remote: TVLiveRemote
    var onStep: (MoveCommandDirection, Int) -> Void
    var onSelect: (Bool) -> Void

    func makeUIView(context: Context) -> TVLivePlaylistPressView {
        let view = TVLivePlaylistPressView()
        view.settings = self
        return view
    }

    func updateUIView(_ view: TVLivePlaylistPressView, context: Context) {
        view.settings = self
        if !isActive { view.stop() }
    }
}

final class TVLivePlaylistPressView: TVWindowRemoteObserverView {
    fileprivate var settings = TVLivePlaylistPresses(isActive: false, watchesSelect: false, remote: TVLiveRemote(),
                                                     onStep: { _, _ in }, onSelect: { _ in })
    override var isActive: Bool { settings.isActive }

    /// How long an arrow is held before it repeats, and how often then: the
    /// page's own guide's.
    private static let firstDelay: TimeInterval = 0.45
    private static let interval: TimeInterval = 0.13

    private var held: MoveCommandDirection?
    private var repeats = 0
    private var timer: Timer?
    private var isSelectDown = false

    override func buildRecognizers() -> [UIGestureRecognizer] {
        let presses = TVArrowPressLifecycleRecognizer()
        let arrows: [UIPress.PressType] = [.upArrow, .downArrow, .leftArrow, .rightArrow]
        presses.allowedPressTypes = arrows.map { NSNumber(value: $0.rawValue) }
        // No touches: a recogniser that took the clickpad's could cancel the
        // touch under the focused button.
        presses.allowedTouchTypes = []
        presses.cancelsTouchesInView = false
        presses.delegate = self
        presses.onBegan = { [weak self] arrow, time in self?.began(Self.direction(arrow), at: time) }
        presses.onEnded = { [weak self] arrow, _ in self?.ended(Self.direction(arrow)) }

        let select = TVLiveSelectLifecycleRecognizer()
        select.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
        select.allowedTouchTypes = []
        select.cancelsTouchesInView = false
        select.delegate = self
        select.onChange = { [weak self] isDown in self?.select(isDown) }
        return [presses, select]
    }

    // Select is only watched while the order is being edited: at any other
    // time the button's own press and hold are all there is.
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is TVLiveSelectLifecycleRecognizer { return isActive && settings.watchesSelect }
        return isActive
    }

    override func recognizersWillDetach() {
        stop()
    }

    private static func direction(_ arrow: TVPressCaptureView.ArrowDirection) -> MoveCommandDirection {
        switch arrow {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        }
    }

    private func began(_ direction: MoveCommandDirection, at time: TimeInterval) {
        stopArrows()
        // Another control has the remote: the press is its own business.
        guard isActive, settings.remote.arrowWentDown(direction, at: time) else { return }
        settings.onStep(direction, 0)
        // The step may have handed the remote to the top bar or the sidebar.
        guard isActive else { return }
        held = direction
        repeats = 0
        let first = Timer(timeInterval: Self.firstDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.startRepeating() }
        }
        RunLoop.main.add(first, forMode: .common)
        timer = first
    }

    private func startRepeating() {
        fire()
        guard held != nil else { return }
        let repeating = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        RunLoop.main.add(repeating, forMode: .common)
        timer = repeating
    }

    private func fire() {
        guard isActive, let held else {
            stopArrows()
            return
        }
        repeats += 1
        settings.onStep(held, repeats)
    }

    private func ended(_ direction: MoveCommandDirection) {
        settings.remote.arrowCameUp(direction)
        if held == direction { stopArrows() }
    }

    private func select(_ isDown: Bool) {
        guard isDown != isSelectDown else { return }
        isSelectDown = isDown
        settings.onSelect(isDown)
    }

    private func stopArrows() {
        timer?.invalidate()
        timer = nil
        held = nil
        repeats = 0
    }

    func stop() {
        stopArrows()
        // A press that lost its release is still let go.
        if isSelectDown { select(false) }
    }
}

/// Follows Select going down and coming up without ever recognising, so the
/// focused button still hears the press.
final class TVLiveSelectLifecycleRecognizer: UIGestureRecognizer {
    var onChange: (Bool) -> Void = { _ in }
    private var isDown = false

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard presses.contains(where: { $0.type == .select }), !isDown else { return }
        isDown = true
        onChange(true)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        lift(presses)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        lift(presses)
    }

    /// A press still down here lost its release.
    override func reset() {
        if isDown {
            isDown = false
            onChange(false)
        }
        super.reset()
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }

    private func lift(_ presses: Set<UIPress>) {
        guard presses.contains(where: { $0.type == .select }), isDown else { return }
        isDown = false
        onChange(false)
        state = .failed
    }
}
#endif
