#if os(tvOS)
import SwiftUI
import UIKit

/// Live's guide on Apple TV: one focus target over the drawn guide.
///
/// Nothing inside it can take focus. The focus engine sees a single button,
/// and every direction, press and hold goes to `TVLiveModel`, which moves
/// the one box. That is what lets Up and Down keep the moment in time and
/// what's on now stay pinned, which rows of native buttons can't do. See
/// "Composite Focus Control" in `docs/apple-tv-focus.md`.
struct TVLiveGuide: View {
    let model: TVLiveModel
    /// The guide has the remote.
    let isFocused: Bool

    @State private var remote = TVLiveRemote()

    var body: some View {
        Button(action: model.select) {
            TVLiveCanvasHost(canvas: model.canvas)
        }
        .buttonStyle(Plain())
        .focusEffectDisabled()
        // Only a swipe's move commands step. An arrow press has stepped
        // already, as its button went down.
        .onMoveCommand { direction in
            if remote.isSwipe(direction) { model.move(direction, isSwipe: true) }
        }
        .onExitCommand { model.back() }
        .onPlayPauseCommand { model.playPause() }
        // A press opens and a hold shows the channel's menu. The hold wins
        // while the button is still down, so its release never also opens.
        .highPriorityGesture(LongPressGesture(minimumDuration: Self.holdDuration).onEnded { _ in model.hold() })
        .background {
            TVLiveArrowPresses(isActive: isFocused, remote: remote) { model.move($0, isHeld: $1) }
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .accessibilityLabel(Text("Live Guide", comment: "Accessibility name of the channel guide on the Live page"))
        .accessibilityAction(named: Text("Channel Options", comment: "Accessibility action that opens a Live channel's menu")) {
            model.hold()
        }
    }

    /// The mock-up's own wait before a press counts as a hold.
    static let holdDuration = 0.45

    /// The label alone: the guide never shrinks or dims under a press.
    private struct Plain: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }
}

/// Puts the model's drawn guide on the page.
private struct TVLiveCanvasHost: UIViewRepresentable {
    let canvas: LiveGuideCanvas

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

/// The arrows' side of the remote, shared by the guide's move commands and
/// its press watcher.
@MainActor
final class TVLiveRemote {
    private var filter = TVLiveArrowFilter()

    func arrowWentDown(_ direction: MoveCommandDirection, at time: TimeInterval) -> Bool {
        filter.pressBegan(direction, at: time)
    }

    func arrowCameUp(_ direction: MoveCommandDirection) {
        filter.pressEnded(direction, at: ProcessInfo.processInfo.systemUptime)
    }

    func isSwipe(_ direction: MoveCommandDirection) -> Bool {
        filter.counts(direction, at: ProcessInfo.processInfo.systemUptime)
    }
}

/// Steps the guide as an arrow goes down and keeps it moving while the
/// arrow is held.
///
/// SwiftUI's move command for an arrow press comes when the button comes
/// up, once, however long it was held. So the press is watched from the
/// window instead, with a recogniser that never recognises and so takes
/// nothing from the focused button.
private struct TVLiveArrowPresses: UIViewRepresentable {
    var isActive: Bool
    let remote: TVLiveRemote
    /// Each step, and whether it's the arrow still being held.
    var onStep: (MoveCommandDirection, Bool) -> Void

    func makeUIView(context: Context) -> TVLiveArrowPressView {
        let view = TVLiveArrowPressView()
        view.settings = self
        return view
    }

    func updateUIView(_ view: TVLiveArrowPressView, context: Context) {
        view.settings = self
        if !isActive { view.stop() }
    }
}

final class TVLiveArrowPressView: TVWindowRemoteObserverView {
    fileprivate var settings = TVLiveArrowPresses(isActive: false, remote: TVLiveRemote()) { _, _ in }
    override var isActive: Bool { settings.isActive }

    /// How long an arrow is held before it repeats, and how often then.
    private static let firstDelay: TimeInterval = 0.45
    private static let interval: TimeInterval = 0.13

    private var held: MoveCommandDirection?
    private var timer: Timer?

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
        return [presses]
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
        stop()
        // Another control has the remote: the press is its own business.
        guard isActive, settings.remote.arrowWentDown(direction, at: time) else { return }
        settings.onStep(direction, false)
        // The step may have handed the remote to the top bar.
        guard isActive else { return }
        held = direction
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
            stop()
            return
        }
        settings.onStep(held, true)
    }

    private func ended(_ direction: MoveCommandDirection) {
        settings.remote.arrowCameUp(direction)
        if held == direction { stop() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        held = nil
    }
}
#endif
