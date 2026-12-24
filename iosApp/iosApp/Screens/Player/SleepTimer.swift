import Foundation
import SwiftUI

/// The player's sleep timer. A timed choice counts down against the clock,
/// a second at a time, and then runs the callback (which pauses playback). End of Episode has no
/// clock: the player asks `itemEnded()` when the item finishes and holds
/// autoplay while `stopsAtEndOfItem` is true. After 2 or 3 Episodes counts
/// finished episodes the same way, and its last one ends as End of Episode
/// does. It lasts for the session only; nothing is saved. Used on the main
/// thread by the player and its controls, which show `remainingSeconds`.
@MainActor
@Observable
final class SleepTimer {
    /// What the viewer picked in the Sleep Timer control.
    enum Choice: Hashable {
        case off
        case minutes(Int)
        case endOfEpisode
        /// Stops after this many episodes, the one playing included.
        case episodes(Int)
    }

    /// The timed choices both players offer, in minutes.
    static let minuteOptions = [15, 30, 45, 60]
    /// The episode counts both players offer after End of Episode.
    static let episodeOptions = [2, 3]

    private(set) var choice: Choice = .off
    private(set) var remainingSeconds: Int = 0
    /// Episodes still to finish, the one playing included. Zero without an
    /// episode count.
    private(set) var remainingEpisodes: Int = 0
    /// The item playing has been counted, so its own end arriving after Play
    /// Now, or after Keep Watching, can't count it again. A reload of the
    /// same item leaves it alone; `itemChanged()` clears it.
    private(set) var currentItemCounted = false

    var isActive: Bool { choice != .off }
    /// Playback stops when the item ends instead of playing the next one.
    var stopsAtEndOfItem: Bool { choice == .endOfEpisode }
    /// An episode count is down to its last episode, which hasn't finished.
    var isOnLastEpisode: Bool { remainingEpisodes == 1 && !currentItemCounted }

    @ObservationIgnored private let tick: Duration
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var onFire: (() -> Void)?

    /// `tick` is how long one counted second lasts; tests shorten it.
    init(tick: Duration = .seconds(1)) {
        self.tick = tick
    }

    /// Installs the action to run when a timed choice ends. Set once by the
    /// player, so the timer itself stays independent of playback.
    func configure(onFire: @escaping () -> Void) {
        self.onFire = onFire
    }

    /// Starts, replaces or cancels the timer.
    func set(_ choice: Choice) {
        switch choice {
        case .off:
            cancel()
        case .minutes(let minutes):
            start(minutes: minutes)
        case .endOfEpisode:
            cancel()
            self.choice = .endOfEpisode
        case .episodes(let count):
            cancel()
            guard count > 0 else { return }
            self.choice = .episodes(count)
            remainingEpisodes = count
        }
    }

    /// Starts or replaces a timed countdown. `minutes <= 0` just cancels it.
    func start(minutes: Int) {
        cancel()
        guard minutes > 0 else { return }
        choice = .minutes(minutes)
        remainingSeconds = minutes * 60

        let tick = tick
        let total = minutes * 60
        // The time left is read from the clock on every wake, not counted in
        // wakes: a wake that comes late (a locked screen, a busy main thread)
        // would otherwise stretch the timer.
        let clock = ContinuousClock()
        let started = clock.now
        task = Task { [weak self] in
            while true {
                try? await Task.sleep(for: tick)
                // A cancelled or replaced countdown stops here, so it never
                // touches the one that took its place.
                guard !Task.isCancelled, let self else { return }
                let remaining = Self.remainingSeconds(total: total, elapsed: clock.now - started, tick: tick)
                if self.remainingSeconds != remaining { self.remainingSeconds = remaining }
                if remaining == 0 { break }
            }
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.choice = .off
            self.onFire?()
        }
    }

    /// The counted seconds left after `elapsed`, where one counted second
    /// lasts `tick`.
    nonisolated static func remainingSeconds(total: Int, elapsed: Duration, tick: Duration) -> Int {
        guard tick > .zero else { return 0 }
        let counted = Int((elapsed / tick).rounded(.down))
        return min(total, max(0, total - counted))
    }

    /// The item finished, or the viewer moved on to the next one. Returns true, and turns the timer off, when it was
    /// waiting for exactly that; a timed countdown carries on. An episode
    /// count goes down by one the first time an item ends, when
    /// `countsAsEpisode`, and is waiting for exactly that on its last.
    @discardableResult
    func itemEnded(countsAsEpisode: Bool = false) -> Bool {
        if case .episodes = choice {
            guard countsAsEpisode, !currentItemCounted else { return false }
            guard remainingEpisodes <= 1 else {
                remainingEpisodes -= 1
                currentItemCounted = true
                return false
            }
            cancel()
            return true
        }
        guard stopsAtEndOfItem else { return false }
        cancel()
        return true
    }

    /// Another item has taken the player, so its own end can be counted.
    func itemChanged() {
        if currentItemCounted { currentItemCounted = false }
    }

    func cancel() {
        task?.cancel()
        task = nil
        choice = .off
        remainingSeconds = 0
        remainingEpisodes = 0
        currentItemCounted = false
    }
}

/// The Sleep Timer control's wording, shared by the iPhone and iPad popover
/// and the Apple TV picker.
enum SleepTimerText {
    static func label(_ choice: SleepTimer.Choice) -> String {
        switch choice {
        case .off:
            return String(localized: "Off")
        case .minutes(let minutes):
            return String(localized: "\(minutes) min", comment: "Sleep timer length in minutes, for example 30 min")
        case .endOfEpisode:
            return String(localized: "End of Episode", comment: "Sleep timer choice: stop when this episode ends")
        case .episodes(let count):
            return String(localized: "After \(count) Episodes", comment: "Sleep timer choice: stop after this many episodes, for example After 2 Episodes")
        }
    }

    /// The chip while an episode count runs.
    static func episodesLeft(_ count: Int) -> String {
        String(localized: "\(count) episodes left", comment: "Sleep timer chip: how many episodes play before it stops")
    }

    /// A stable ID for pickers that select by string.
    static func id(_ choice: SleepTimer.Choice) -> String {
        switch choice {
        case .off: return "off"
        case .minutes(let minutes): return String(minutes)
        case .endOfEpisode: return "end"
        case .episodes(let count): return episodesPrefix + String(count)
        }
    }

    private static let episodesPrefix = "episodes-"

    static func choice(id: String) -> SleepTimer.Choice? {
        if id.hasPrefix(episodesPrefix) {
            return Int(id.dropFirst(episodesPrefix.count)).flatMap { $0 > 0 ? .episodes($0) : nil }
        }
        switch id {
        case "off": return .off
        case "end": return .endOfEpisode
        default: return Int(id).flatMap { $0 > 0 ? .minutes($0) : nil }
        }
    }
}
