import SwiftUI

/// What live TV's controls on every device share: when they show, and the
/// words on them. Everything they do is a call on `LiveBroadcastPlayer`.
@MainActor
@Observable
final class LiveBroadcastControlsState {
    private(set) var isShown = false
    /// Something is open over the picture, so they stay.
    var isHeld = false { didSet { if isHeld != oldValue { show() } } }
    /// A finger is down on one of them, so they stay under it.
    @ObservationIgnored var isPressed = false { didSet { if isPressed { hiding?.cancel() } } }
    @ObservationIgnored private var hiding: Task<Void, Never>?
    static let time: Duration = .seconds(5)

    /// Shows them and starts the wait again. They stay while paused.
    func show(staying: Bool = false) {
        hiding?.cancel()
        isShown = true
        guard !isHeld, !isPressed, !staying else { return }
        hiding = Task { [weak self] in
            try? await Task.sleep(for: Self.time)
            guard !Task.isCancelled else { return }
            self?.isShown = false
        }
    }

    func hide() {
        hiding?.cancel()
        guard !isHeld else { return }
        isShown = false
    }

    func toggle(staying: Bool) { if isShown { hide() } else { show(staying: staying) } }
}

/// The channel over what's on, as the player shows a series over an episode.
struct LiveBroadcastCaption {
    /// Nil when nothing is known, and the channel is the title.
    let channel: String?
    let title: String

    @MainActor
    init(_ player: LiveBroadcastPlayer) {
        let name = player.channel?.shownName() ?? ""
        if let show = player.programme, !show.isFiller {
            // An event's channel goes by its short name.
            channel = player.channel?.shownName(show.eventChannel)
            title = show.title.title
        } else {
            channel = nil
            // The match in its name wasn't on at an earlier hour.
            title = player.isInPast ? player.channel.map(Self.channelAlone) ?? name : name
        }
    }

    /// A channel named for an event, without the event.
    @MainActor
    static func channelAlone(_ channel: LiveBroadcast) -> String {
        channel.shownName(LivePlaylistStore.shared.guide.event(channel.id)?.channel)
    }
}

enum LiveBroadcastText {
    /// A track's row: its name, and what kind it is.
    static func detail(_ track: PlayerTrack) -> String? {
        let parts = track.attributePillLabels(includeLanguage: track.normalizedLanguageCode == nil)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @MainActor static let sleepChoices: [SleepTimer.Choice] = [.off] + SleepTimer.minuteOptions.map { .minutes($0) }
}
