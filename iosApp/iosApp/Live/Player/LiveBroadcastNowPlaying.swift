import Foundation
import MediaPlayer

/// A playlist's channel on the Lock Screen, in Control Centre and on Apple
/// TV's own controls: its name, what's on, and Play and Pause. A channel is
/// always at live, so there's nothing to skip or scrub, and no artwork is
/// fetched. Never an address.
@MainActor
final class LiveBroadcastNowPlaying {
    enum Command { case play, pause, toggle }

    private var targets: [(MPRemoteCommand, Any)] = []
    private var act: ((Command) -> Void)?

    func show(_ title: String, on channel: String?, isPlaying: Bool, act: @escaping (Command) -> Void) {
        self.act = act
        listen()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let channel { info[MPMediaItemPropertyArtist] = channel }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func end() {
        act = nil
        guard !targets.isEmpty else { return }
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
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
