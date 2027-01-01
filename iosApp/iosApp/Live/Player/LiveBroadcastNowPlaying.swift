import Foundation
import MediaPlayer

/// A playlist's channel on the Lock Screen, in Control Centre and on Apple
/// TV's own controls: its name, what's on, and Play and Pause. At live there's
/// nothing to skip or scrub. A programme from the channel's past has a time
/// reached, a length and skips. No artwork is fetched. Never an address.
@MainActor
final class LiveBroadcastNowPlaying {
    enum Command { case play, pause, toggle, skip(TimeInterval), seek(TimeInterval) }

    /// How far into a past programme it is.
    struct Past: Equatable {
        var elapsed: TimeInterval
        var length: TimeInterval
    }

    private var targets: [(MPRemoteCommand, Any)] = []
    private var skips: [(MPRemoteCommand, Any)] = []
    private var act: ((Command) -> Void)?

    func show(_ title: String, on channel: String?, isPlaying: Bool, past: Past? = nil, act: @escaping (Command) -> Void) {
        self.act = act
        listen()
        if past == nil { stopSkips() } else { listenForSkips() }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyIsLiveStream: past == nil,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let channel { info[MPMediaItemPropertyArtist] = channel }
        if let past {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = past.elapsed
            info[MPMediaItemPropertyPlaybackDuration] = past.length
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func end() {
        act = nil
        stopSkips()
        guard !targets.isEmpty else { return }
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func stopSkips() {
        for (command, target) in skips {
            command.removeTarget(target)
            command.isEnabled = false
        }
        skips = []
    }

    private func listenForSkips() {
        guard skips.isEmpty else { return }
        let centre = MPRemoteCommandCenter.shared()
        centre.skipBackwardCommand.preferredIntervals = [10]
        centre.skipForwardCommand.preferredIntervals = [30]
        let commands: [(MPRemoteCommand, @MainActor (MPRemoteCommandEvent) -> Command?)] = [
            (centre.skipBackwardCommand, { ($0 as? MPSkipIntervalCommandEvent).map { .skip(-$0.interval) } }),
            (centre.skipForwardCommand, { ($0 as? MPSkipIntervalCommandEvent).map { .skip($0.interval) } }),
            (centre.changePlaybackPositionCommand, { ($0 as? MPChangePlaybackPositionCommandEvent).map { .seek($0.positionTime) } }),
        ]
        for (command, meaning) in commands {
            command.isEnabled = true
            skips.append((command, command.addTarget { [weak self] event in
                // As below.
                nonisolated(unsafe) let event = event
                return MainActor.assumeIsolated {
                    guard let act = self?.act, let command = meaning(event) else { return .noActionableNowPlayingItem }
                    act(command)
                    return .success
                }
            }))
        }
    }

    private func listen() {
        guard targets.isEmpty else { return }
        let centre = MPRemoteCommandCenter.shared()
        let commands: [(MPRemoteCommand, Command)] = [
            (centre.playCommand, .play), (centre.pauseCommand, .pause), (centre.togglePlayPauseCommand, .toggle),
        ]
        for (command, meaning) in commands {
            command.isEnabled = true
            targets.append((command, command.addTarget { [weak self] _ in
                // MediaPlayer calls these on the main thread.
                MainActor.assumeIsolated {
                    guard let act = self?.act else { return .noActionableNowPlayingItem }
                    act(meaning)
                    return .success
                }
            }))
        }
    }
}
