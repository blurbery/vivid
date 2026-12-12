#if os(iOS)
import SwiftUI
import UIKit

/// The player's hardware keyboard shortcuts on iPhone and iPad.
///
/// - Space: play or pause.
/// - Left and Right: back and forward 10 seconds, as the centre buttons do.
/// - Up and Down: system volume, one step.
/// - M: mute or restore the system volume.
/// - S: open the Subtitles popover.
/// - F: Fit, then Fill, then Stretch, then Fit again.
/// - Escape: close the player.
///
/// `command(for:modifiers:isRepeat:state:)` decides what a key does and has
/// no side effects. `MobilePlayerKeyboardShortcuts` carries a command out,
/// and `MobilePlayerKeyCommandView` is the only place UIKit hands keys over.
enum MobilePlayerKeyboardShortcut {
    enum Key: CaseIterable, Hashable {
        case space, leftArrow, rightArrow, upArrow, downArrow, m, s, f, escape

        /// The key as `UIKeyCommand` names it.
        @MainActor var input: String {
            switch self {
            case .space: " "
            case .leftArrow: UIKeyCommand.inputLeftArrow
            case .rightArrow: UIKeyCommand.inputRightArrow
            case .upArrow: UIKeyCommand.inputUpArrow
            case .downArrow: UIKeyCommand.inputDownArrow
            case .m: "m"
            case .s: "s"
            case .f: "f"
            case .escape: UIKeyCommand.inputEscape
            }
        }

        @MainActor init?(input: String) {
            let lowered = input.lowercased()
            guard let key = Self.allCases.first(where: { $0.input.lowercased() == lowered }) else { return nil }
            self = key
        }

        /// Whether holding the key down repeats it. Skips gather into one
        /// seek once the presses stop and a volume step is harmless, while a
        /// repeating toggle would flip back and forth.
        var repeats: Bool {
            switch self {
            case .leftArrow, .rightArrow, .upArrow, .downArrow: true
            case .space, .m, .s, .f, .escape: false
            }
        }
    }

    enum Command: Equatable {
        case togglePlayPause
        case skipBackward
        case skipForward
        case volumeUp
        case volumeDown
        case toggleMute
        case openSubtitles
        case cycleVideoGravity
        case closePlayer
    }

    /// What the player is doing when a key arrives.
    struct State: Equatable {
        /// An item is loaded and playing or paused: not loading, not failed
        /// and not on Next Up.
        var isPlaybackActive = true
        var isScreenLocked = false
        /// A text field or search field is being typed in.
        var isTextInputActive = false
        /// A popover, sheet, menu or picker is open over the player.
        var isSheetPresented = false
    }

    /// Modifiers that hand the key to the system or to another shortcut.
    /// Caps Lock and the number pad flag (which arrow keys can carry) don't.
    static let ignoredModifiers: UIKeyModifierFlags = [.command, .control, .alternate, .shift]

    /// How far Left and Right skip, the same as the centre buttons.
    static let skipSeconds: Double = 10

    /// One press of Up or Down: a sixteenth, the volume buttons' own step.
    static let volumeStep = 1.0 / 16.0

    /// The level M restores when the volume was already at zero.
    static let unmuteFallbackLevel = 0.25

    /// The command a key press stands for, or nil when it does nothing.
    static func command(
        for key: Key,
        modifiers: UIKeyModifierFlags = [],
        isRepeat: Bool = false,
        state: State
    ) -> Command? {
        guard modifiers.isDisjoint(with: ignoredModifiers) else { return nil }
        guard !state.isTextInputActive, !state.isSheetPresented, !state.isScreenLocked else { return nil }
        if isRepeat, !key.repeats { return nil }
        // Close is on screen while loading, on Next Up and beside a failure
        // too, so Escape works there as well.
        if key == .escape { return .closePlayer }
        guard state.isPlaybackActive else { return nil }
        switch key {
        case .space: return .togglePlayPause
        case .leftArrow: return .skipBackward
        case .rightArrow: return .skipForward
        case .upArrow: return .volumeUp
        case .downArrow: return .volumeDown
        case .m: return .toggleMute
        case .s: return .openSubtitles
        case .f: return .cycleVideoGravity
        case .escape: return .closePlayer
        }
    }

    /// Fit, Fill, Stretch and round again.
    static func videoGravity(after current: VideoGravity) -> VideoGravity {
        switch current {
        case .fit: .fill
        case .fill: .stretch
        case .stretch: .fit
        }
    }

    /// The volume one step up (`direction` above zero) or down from `level`.
    static func volume(_ level: Double, steppedBy direction: Int) -> Double {
        min(max(level + Double(direction.signum()) * volumeStep, 0), 1)
    }
}

/// What M does. iOS has no mute to switch, so M takes the system volume to
/// zero and remembers where it was.
struct MobilePlayerKeyboardMute: Equatable {
    private(set) var restoreLevel: Double?

    /// The level to set for one press of M at `level`: zero, or the level
    /// from before the last mute.
    mutating func toggledLevel(from level: Double) -> Double {
        if level > 0 {
            restoreLevel = level
            return 0
        }
        defer { restoreLevel = nil }
        return restoreLevel ?? MobilePlayerKeyboardShortcut.unmuteFallbackLevel
    }
}

/// Tells a held key's repeats from fresh presses, before iOS 26.
///
/// UIKit repeats a key command while its key is held, and before iOS 26 has
/// no switch for that. A held key sends its first repeat after a delay of
/// about half a second and the rest a few hundredths of a second apart. A
/// deliberate second tap comes slower than the repeats, and its press is
/// reported as a new one when UIKit reports presses at all.
///
/// So a command is a repeat when:
/// - it follows the last command for its key too closely to be a tap, or
/// - the key is known to be down, has already acted during this press, and
///   the command comes within the delay before repeats start.
///
/// The rules lean towards letting a repeat through over losing a tap. When
/// UIKit doesn't report a key's presses, the first repeat of a hold gets
/// through and the rest are dropped. A command that was dropped never
/// lengthens the delay window, which runs from the last command that acted.
struct MobilePlayerKeyRepeatTracker {
    typealias Key = MobilePlayerKeyboardShortcut.Key

    /// Commands closer together than this are one hold's repeats. Repeats
    /// come 30 to 100 ms apart; two taps of one key don't.
    static let repeatInterval: TimeInterval = 0.12
    /// How long after a command that acted a key known to be down can send
    /// its first repeat: a little over the delay before repeats start.
    static let repeatDelay: TimeInterval = 0.7

    private var down: Set<Key> = []
    /// Keys that have acted since their press began.
    private var acted: Set<Key> = []
    private var lastCommand: [Key: TimeInterval] = [:]
    private var lastActed: [Key: TimeInterval] = [:]

    /// A key went down at `now` (system uptime).
    mutating func pressBegan(_ key: Key, at now: TimeInterval) {
        down.insert(key)
        // UIKit may run the command before it reports the press it came
        // from. Any older command belongs to an earlier press.
        if let last = lastCommand[key], now - last < Self.repeatInterval { return }
        acted.remove(key)
    }

    /// A key came up, or its press was cancelled.
    mutating func pressEnded(_ key: Key) {
        down.remove(key)
        acted.remove(key)
        lastCommand[key] = nil
        lastActed[key] = nil
    }

    /// Notes a command for `key` at `now` (system uptime) and says whether
    /// it repeats an earlier one from the same hold.
    mutating func commandIsRepeat(_ key: Key, at now: TimeInterval) -> Bool {
        let isRepeat = isRepeat(key, at: now)
        lastCommand[key] = now
        if !isRepeat {
            lastActed[key] = now
            acted.insert(key)
        }
        return isRepeat
    }

    private func isRepeat(_ key: Key, at now: TimeInterval) -> Bool {
        if let last = lastCommand[key], now - last < Self.repeatInterval { return true }
        guard down.contains(key), acted.contains(key), let last = lastActed[key] else { return false }
        return now - last < Self.repeatDelay
    }

    /// Forgets every held key, when the keys go elsewhere.
    mutating func reset() {
        self = .init()
    }
}

/// The system volume the keys work from.
///
/// The audio session reports a new level a moment after it's set, so a held
/// Up or Down, or a quick second M, would start from the old one. For a short
/// while after a key sets a level, that level stands in for the reported one,
/// as long as the reported one is a level the keys account for: one they set,
/// or the one reported when they set it. Any other level was set elsewhere
/// (the volume buttons, Control Centre) and counts straight away.
struct MobilePlayerKeyboardVolumeTarget: Equatable {
    /// How long a level set by a key stands in for the reported one.
    static let settleSeconds: TimeInterval = 0.5
    /// Reported levels this close are the same level. The system's own
    /// steps are sixteenths.
    static let tolerance = 0.005

    private var level: Double?
    private var setAt: TimeInterval = 0
    /// The levels the session may still report while the sets settle.
    private var accountedFor: [Double] = []

    /// The level to step or toggle from at `now` (system uptime).
    func current(reported: Double, at now: TimeInterval) -> Double {
        guard let level, now - setAt < Self.settleSeconds,
              accountedFor.contains(where: { abs($0 - reported) < Self.tolerance }) else { return reported }
        return level
    }

    /// A key set the system volume to `level` at `now`, while the session
    /// reported `reported`.
    mutating func didSet(_ level: Double, replacing reported: Double, at now: TimeInterval) {
        if self.level == nil || now - setAt >= Self.settleSeconds {
            accountedFor.removeAll()
        }
        accountedFor.append(reported)
        accountedFor.append(level)
        self.level = level
        setAt = now
    }
}

extension Notification.Name {
    /// S was pressed: `MobilePlayerControls` opens its Subtitles popover.
    /// The object is the player's view model.
    static let mobilePlayerSubtitlesShortcut = Notification.Name("mobilePlayerSubtitlesShortcut")
}

extension View {
    /// Adds the hardware keyboard shortcuts to the iPhone and iPad player.
    /// Nothing is drawn.
    func mobilePlayerKeyboardShortcuts(
        _ viewModel: PlayerViewModel,
        isScreenLocked: Bool = false,
        onClose: @escaping () -> Void
    ) -> some View {
        modifier(MobilePlayerKeyboardShortcuts(viewModel: viewModel, isScreenLocked: isScreenLocked, onClose: onClose))
    }
}

/// Carries the shortcuts out through the same calls the on-screen controls
/// make, so the auto-hide and replay subtitles behave as they do for a tap.
///
/// Volume goes through its own `MobilePlayerSystemVolume`, the system output
/// level, as the volume capsule does. The player's own gain is never touched,
/// so nothing is left quiet with no control on screen to undo it.
struct MobilePlayerKeyboardShortcuts: ViewModifier {
    let viewModel: PlayerViewModel
    var isScreenLocked = false
    let onClose: () -> Void

    @State private var systemVolume = MobilePlayerSystemVolume()
    @State private var mute = MobilePlayerKeyboardMute()
    @State private var volumeTarget = MobilePlayerKeyboardVolumeTarget()
    @State private var isOpeningSubtitles = false
    /// Goes up whenever a text field starts or stops editing, so the key
    /// view checks again who has the keys.
    @State private var textEditingChanges = 0

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    MobilePlayerSystemVolumeReader(volume: systemVolume)
                    MobilePlayerKeyCommandReader(
                        state: state,
                        // Showing or hiding the controls runs an update, which
                        // takes the keys back if something else had them.
                        controlsAreShowing: viewModel.showControls,
                        textEditingChanges: textEditingChanges,
                        perform: perform
                    )
                }
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in
                textEditingChanges += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { _ in
                textEditingChanges += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { _ in
                textEditingChanges += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { _ in
                textEditingChanges += 1
            }
    }

    private var state: MobilePlayerKeyboardShortcut.State {
        .init(
            isPlaybackActive: !viewModel.isLoading && viewModel.error == nil && !viewModel.showNextUpScreen,
            isScreenLocked: isScreenLocked,
            // The key view only gets keys while no text field has them, and
            // looks at the first responder itself before taking them back.
            isTextInputActive: false,
            // An open popover and the AirPlay route sheet both pin the controls.
            isSheetPresented: viewModel.touchControlsPinned
        )
    }

    private func perform(_ command: MobilePlayerKeyboardShortcut.Command) {
        switch command {
        case .togglePlayPause:
            viewModel.togglePlayPause()
        case .skipBackward:
            viewModel.skipBackward(MobilePlayerKeyboardShortcut.skipSeconds)
        case .skipForward:
            viewModel.skipForward(MobilePlayerKeyboardShortcut.skipSeconds)
        case .volumeUp:
            changeVolume { MobilePlayerKeyboardShortcut.volume($0, steppedBy: 1) }
        case .volumeDown:
            changeVolume { MobilePlayerKeyboardShortcut.volume($0, steppedBy: -1) }
        case .toggleMute:
            changeVolume { mute.toggledLevel(from: $0) }
        case .openSubtitles:
            openSubtitles()
        case .cycleVideoGravity:
            viewModel.setVideoGravity(MobilePlayerKeyboardShortcut.videoGravity(after: viewModel.settings.videoGravity))
        case .closePlayer:
            onClose()
        }
    }

    /// Shows the controls, so the volume capsule shows the new level, or
    /// shows itself dimmed when this output has no volume to change.
    private func changeVolume(_ level: (Double) -> Double) {
        systemVolume.refresh()
        if systemVolume.canAdjust {
            let now = ProcessInfo.processInfo.systemUptime
            let reported = systemVolume.value
            let target = level(volumeTarget.current(reported: reported, at: now))
            systemVolume.set(target)
            volumeTarget.didSet(target, replacing: reported, at: now)
        }
        viewModel.revealControls()
    }

    /// How long the controls get to appear before the popover opens.
    private static let subtitlesAnchorDelay: Duration = .milliseconds(150)

    private func openSubtitles() {
        let model = viewModel
        if model.showControls {
            NotificationCenter.default.post(name: .mobilePlayerSubtitlesShortcut, object: model)
            return
        }
        // The popover hangs off the Subtitles button, which is only there
        // once the controls have been drawn. Opening it in the same update
        // that shows them can leave it unpresented with the controls pinned.
        guard !isOpeningSubtitles else { return }
        isOpeningSubtitles = true
        model.revealControls()
        Task { @MainActor in
            try? await Task.sleep(for: Self.subtitlesAnchorDelay)
            isOpeningSubtitles = false
            // Anything that changed in the meantime wins: a new load, a
            // popover opened by hand, or the controls hidden again.
            guard model.showControls, !model.touchControlsPinned, !model.isLoading,
                  model.error == nil, !model.showNextUpScreen else { return }
            NotificationCenter.default.post(name: .mobilePlayerSubtitlesShortcut, object: model)
        }
    }
}

/// Mounts `MobilePlayerKeyCommandView` and keeps it up to date.
struct MobilePlayerKeyCommandReader: UIViewRepresentable {
    let state: MobilePlayerKeyboardShortcut.State
    let controlsAreShowing: Bool
    let textEditingChanges: Int
    let perform: @MainActor (MobilePlayerKeyboardShortcut.Command) -> Void

    func makeUIView(context: Context) -> MobilePlayerKeyCommandView {
        let view = MobilePlayerKeyCommandView()
        view.state = state
        view.perform = perform
        return view
    }

    func updateUIView(_ uiView: MobilePlayerKeyCommandView, context: Context) {
        uiView.state = state
        uiView.perform = perform
        uiView.takeKeysSoon()
    }

    static func dismantleUIView(_ uiView: MobilePlayerKeyCommandView, coordinator: ()) {
        uiView.perform = nil
        _ = uiView.resignFirstResponder()
    }
}

/// Finds the first responder with public API: an action sent to no target
/// goes to the first responder, which answers with itself.
@MainActor
private enum MobilePlayerFirstResponder {
    static weak var found: UIResponder?

    static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(UIResponder.mobilePlayerReportFirstResponder(_:)), to: nil, from: nil, for: nil)
        defer { found = nil }
        return found
    }
}

private extension UIResponder {
    @objc func mobilePlayerReportFirstResponder(_ sender: Any?) {
        MobilePlayerFirstResponder.found = self
    }
}

/// An invisible view that holds first responder while the player is up and
/// offers the shortcuts as key commands.
///
/// Why key commands on a first responder of its own:
/// - A key command that doesn't ask for priority over system behaviour comes
///   after the focus engine and text editing. With Full Keyboard Access on,
///   Tab, Space and the arrows keep moving and pressing the focused control,
///   and VoiceOver's own keys never get here.
/// - The view has no subviews, so it's in the responder chain only while it
///   is first responder itself. A text field that takes first responder
///   takes the keys with it, and typing "s" or a space can't reach these.
/// - On iOS 26 and later the toggles are marked non-repeatable. Before that
///   a held key's repeats are told apart (`MobilePlayerKeyRepeatTracker`)
///   and the routing drops them for the toggles.
/// - The commands have no titles, so nothing is added to the shortcut list
///   iPadOS shows while Command is held.
final class MobilePlayerKeyCommandView: UIView {
    var state = MobilePlayerKeyboardShortcut.State()
    var perform: (@MainActor (MobilePlayerKeyboardShortcut.Command) -> Void)?

    private lazy var commands = Self.makeKeyCommands()
    private var isTakingKeys = false
    private var repeats = MobilePlayerKeyRepeatTracker()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Each key plain and with Caps Lock on.
    static func makeKeyCommands() -> [UIKeyCommand] {
        MobilePlayerKeyboardShortcut.Key.allCases.flatMap { key in
            [UIKeyModifierFlags(), .alphaShift].map { modifiers in
                let command = UIKeyCommand(
                    input: key.input,
                    modifierFlags: modifiers,
                    action: #selector(handleKeyCommand(_:))
                )
                command.wantsPriorityOverSystemBehavior = false
                if #available(iOS 26.0, *) {
                    command.repeatBehavior = key.repeats ? .repeatable : .nonRepeatable
                }
                return command
            }
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    /// The view is never a touch target.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    /// Only the keys that do something now, so a key the player isn't using
    /// (Escape with a popover open, say) carries on up the responder chain.
    override var keyCommands: [UIKeyCommand]? {
        let state = liveState
        return commands.filter { Self.command(for: $0, state: state) != nil }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeKeysSoon()
    }

    /// Becomes first responder after the current update, unless something is
    /// presented over the player or a text input has the keys.
    func takeKeysSoon() {
        guard !isTakingKeys else { return }
        isTakingKeys = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isTakingKeys = false
            guard self.window != nil, !self.isFirstResponder else { return }
            let state = self.liveState
            guard !state.isTextInputActive, !state.isSheetPresented,
                  !(MobilePlayerFirstResponder.current is UITextInput) else { return }
            self.becomeFirstResponder()
        }
    }

    override func resignFirstResponder() -> Bool {
        repeats.reset()
        return super.resignFirstResponder()
    }

    // The presses only feed the repeat tracker. They always go on to
    // `super`, which is what lets UIKit run the key commands and the system
    // behaviour ahead of them.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let now = ProcessInfo.processInfo.systemUptime
        for key in Self.shortcutKeys(in: presses) { repeats.pressBegan(key, at: now) }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for key in Self.shortcutKeys(in: presses) { repeats.pressEnded(key) }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for key in Self.shortcutKeys(in: presses) { repeats.pressEnded(key) }
        super.pressesCancelled(presses, with: event)
    }

    private static func shortcutKeys(in presses: Set<UIPress>) -> [MobilePlayerKeyboardShortcut.Key] {
        presses.compactMap { press in
            press.key.flatMap { MobilePlayerKeyboardShortcut.Key(input: $0.charactersIgnoringModifiers) }
        }
    }

    @objc private func handleKeyCommand(_ sender: UIKeyCommand) {
        guard let input = sender.input, let key = MobilePlayerKeyboardShortcut.Key(input: input) else { return }
        let isRepeat: Bool
        if #available(iOS 26.0, *) {
            // `repeatBehavior` already keeps the toggles from repeating.
            isRepeat = false
        } else {
            isRepeat = repeats.commandIsRepeat(key, at: ProcessInfo.processInfo.systemUptime)
        }
        guard let command = MobilePlayerKeyboardShortcut.command(
            for: key, modifiers: sender.modifierFlags, isRepeat: isRepeat, state: liveState
        ) else { return }
        perform?(command)
    }

    /// What a key command would do on a first press.
    private static func command(
        for keyCommand: UIKeyCommand,
        state: MobilePlayerKeyboardShortcut.State
    ) -> MobilePlayerKeyboardShortcut.Command? {
        guard let input = keyCommand.input, let key = MobilePlayerKeyboardShortcut.Key(input: input) else { return nil }
        return MobilePlayerKeyboardShortcut.command(for: key, modifiers: keyCommand.modifierFlags, state: state)
    }

    /// The state from SwiftUI, plus anything UIKit has presented over the
    /// player that the view model doesn't know about, such as a system alert.
    private var liveState: MobilePlayerKeyboardShortcut.State {
        var state = state
        if hostViewController?.presentedViewController != nil {
            state.isSheetPresented = true
        }
        return state
    }

    private var hostViewController: UIViewController? {
        var responder = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
#endif
