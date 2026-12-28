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

    @State private var holds = TVLiveHolds()

    var body: some View {
        Button(action: model.select) {
            TVLiveCanvasHost(canvas: model.canvas)
        }
        .buttonStyle(Plain())
        .focusEffectDisabled()
        .onMoveCommand { direction in
            holds.sawMoveCommand(direction)
            model.move(direction)
        }
        .onExitCommand { model.back() }
        .onPlayPauseCommand { model.playPause() }
        // A press opens and a hold shows the channel's menu. The hold wins
        // while the button is still down, so its release never also opens.
        .highPriorityGesture(LongPressGesture(minimumDuration: Self.holdDuration).onEnded { _ in model.hold() })
        .background {
            TVLiveHoldRepeat(isActive: isFocused, holds: holds) { model.move($0) }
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

/// Which arrows are down, shared by the guide's move commands and its
/// repeat timer so the two never step for the same thing twice.
@MainActor
final class TVLiveHolds {
    /// When each arrow that's still down was pressed.
    private var pressed: [MoveCommandDirection: TimeInterval] = [:]
    /// The system turned out to repeat move commands itself while an arrow
    /// is held, so the guide's own repeat stays off.
    private(set) var systemRepeats = false
    var onSystemRepeat: () -> Void = {}

    /// A move command that arrives well after its arrow went down, with the
    /// arrow still down, can only be the system repeating.
    private static let firstCommandWindow: TimeInterval = 0.3

    func pressBegan(_ direction: MoveCommandDirection) {
        pressed[direction] = ProcessInfo.processInfo.systemUptime
    }

    func pressEnded(_ direction: MoveCommandDirection) {
        pressed[direction] = nil
    }

    func sawMoveCommand(_ direction: MoveCommandDirection) {
        guard !systemRepeats, let began = pressed[direction],
              ProcessInfo.processInfo.systemUptime - began > Self.firstCommandWindow else { return }
        systemRepeats = true
        onSystemRepeat()
    }
}

/// Keeps the box moving while a direction is held.
///
/// SwiftUI reports one move command for each press, however long the button
/// stays down. This watches the arrows' press and release from the window,
/// without recognising anything, so the first step is still the move
/// command's, and adds the steps after it. Should a system start repeating
/// move commands itself, `TVLiveHolds` notices the first one and this stops
/// for good.
private struct TVLiveHoldRepeat: UIViewRepresentable {
    var isActive: Bool
    let holds: TVLiveHolds
    var onRepeat: (MoveCommandDirection) -> Void

    func makeUIView(context: Context) -> TVLiveHoldRepeatView {
        let view = TVLiveHoldRepeatView()
        view.settings = self
        holds.onSystemRepeat = { [weak view] in view?.stop() }
        return view
    }

    func updateUIView(_ view: TVLiveHoldRepeatView, context: Context) {
        view.settings = self
        if !isActive { view.stop() }
    }
}

final class TVLiveHoldRepeatView: TVWindowRemoteObserverView {
    fileprivate var settings = TVLiveHoldRepeat(isActive: false, holds: TVLiveHolds()) { _ in }
    override var isActive: Bool { settings.isActive }

    /// How long a direction is held before it repeats, and how often then.
    private static let firstDelay: TimeInterval = 0.5
    private static let interval: TimeInterval = 0.13

    private var held: TVPressCaptureView.ArrowDirection?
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
        presses.onBegan = { [weak self] arrow, _ in self?.began(arrow) }
        presses.onEnded = { [weak self] arrow, _ in self?.ended(arrow) }
        return [presses]
    }

    override func recognizersWillDetach() {
        stop()
    }

    private func direction(_ arrow: TVPressCaptureView.ArrowDirection) -> MoveCommandDirection {
        switch arrow {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        }
    }

    private func began(_ arrow: TVPressCaptureView.ArrowDirection) {
        stop()
        settings.holds.pressBegan(direction(arrow))
        guard isActive, !settings.holds.systemRepeats else { return }
        held = arrow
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
        settings.onRepeat(direction(held))
    }

    private func ended(_ arrow: TVPressCaptureView.ArrowDirection) {
        settings.holds.pressEnded(direction(arrow))
        if held == arrow { stop() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        held = nil
    }
}
#endif
