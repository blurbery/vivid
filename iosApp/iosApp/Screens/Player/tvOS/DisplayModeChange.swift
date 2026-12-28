#if os(tvOS)
import AVFoundation
import AVKit
import UIKit

/// Follows the TV through a change of mode that Live asked for in the middle
/// of a title. Most TVs go black for a second or two, and the audio output
/// can disappear and come back with the picture.
@MainActor
final class DisplayModeChange {
    /// The TV was asked to change, and either hasn't answered or has only
    /// just finished. The audio output isn't worth comparing until it has.
    private(set) var isSettling = false

    /// How long the TV has to begin once it's asked, and how long its audio
    /// output takes to come back once it's done.
    static let startLimit = Duration.milliseconds(1500)
    static let settleTime = Duration.seconds(2)
    /// A change that never reports its end counts as over after this.
    static let endLimit = Duration.seconds(8)

    private enum Stage { case idle, asked, changing }
    private var stage = Stage.idle
    private var observers: [NSObjectProtocol] = []
    private var settling: Task<Void, Never>?
    private let center: NotificationCenter
    private let onSettled: @MainActor () -> Void

    init(center: NotificationCenter = .default, onSettled: @escaping @MainActor () -> Void) {
        self.center = center
        self.onSettled = onSettled
    }

    deinit {
        MainActor.assumeIsolated {
            settling?.cancel()
            for observer in observers { center.removeObserver(observer) }
        }
    }

    /// Call just before asking, so nothing the TV does is missed.
    func willAsk() {
        if observers.isEmpty {
            observers = [
                center.addObserver(forName: .AVDisplayManagerModeSwitchStart, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.changeStarted() }
                },
                center.addObserver(forName: .AVDisplayManagerModeSwitchEnd, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.changeEnded() }
                },
            ]
        }
        isSettling = true
        // One already under way is part of this change.
        if stage != .changing {
            stage = .asked
            settle(after: Self.startLimit)
        }
    }

    /// Nothing was asked after all.
    func cancel() {
        guard stage == .asked else { return }
        settle(after: .zero)
    }

    /// Waits for the change to begin. False when it hasn't by then, as when
    /// the TV was already in the mode or matching is off in Settings.
    func begins(within limit: Duration) async -> Bool {
        await poll(limit) { $0.stage == .changing }
        return stage == .changing
    }

    /// Waits for the change to end. False when the TV is still busy with it.
    func ends(within limit: Duration) async -> Bool {
        await poll(limit) { $0.stage != .changing }
        return stage != .changing
    }

    private func poll(_ limit: Duration, until met: (DisplayModeChange) -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while !met(self), ContinuousClock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func changeStarted() {
        guard isSettling else { return }
        stage = .changing
        settle(after: Self.endLimit)
    }

    private func changeEnded() {
        guard stage == .changing else { return }
        stage = .asked
        settle(after: Self.settleTime)
    }

    private func settle(after wait: Duration) {
        settling?.cancel()
        settling = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self else { return }
            self.stage = .idle
            self.isSettling = false
            self.onSettled()
        }
    }
}

/// Matching the TV to a Live title: once, when its picture has filled the
/// screen and stopped moving, and back to 60 Hz before it shrinks.
extension PlayerViewModel {
    /// The rate the guide and its animations run at.
    static let restingRefreshRate: Double = 60

    /// Matches the TV to the title that's playing, and to those that follow
    /// it while Live is at full screen.
    func matchDisplayAtFullScreen() {
        guard vividEngine.displayMatching == .deferred else { return }
        displayChange.willAsk()
        vividEngine.setDisplayMatching(.automatic)
    }

    /// Returns the TV to 60 Hz with the title's range kept, so there's as
    /// little to change as possible. Comes back once the picture can shrink:
    /// true to show it moving, false while the TV is black, where it's better
    /// put in its place unseen.
    func restDisplay() async -> Bool {
        displayChange.willAsk()
        guard vividEngine.returnRefreshRate(to: Self.restingRefreshRate) else {
            // Already there. A change that's still on its way is waited for.
            displayChange.cancel()
            return await displayChange.ends(within: .milliseconds(300))
        }
        // A TV with Quick Media Switching is done almost at once and never
        // goes black.
        guard await displayChange.begins(within: .milliseconds(400)) else { return true }
        return await displayChange.ends(within: .milliseconds(300))
    }
}
#endif
