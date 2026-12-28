#if os(tvOS)
import Foundation

/// What the Apple TV page calls a title, with Hide Episode Spoilers kept: an
/// unwatched episode's own name and description are covered wherever the
/// setting covers them, in the guide's rows, the words above it and the
/// VoiceOver list.
@MainActor
enum TVLiveWords {
    /// The guide's name for a title: the film or series, or the episode on a
    /// series' own channel.
    static func title(_ programme: LiveProgramme) -> String {
        LiveGuideText.isOwnSeries(programme) ? LiveSpoilers.title(of: programme) : programme.title.title
    }

    /// The line under the logo: "S1:E3 · Bliss", only "S1:E3" when the
    /// episode's name is covered, or a film's year and genres.
    static func detail(_ programme: LiveProgramme) -> String {
        guard let episode = programme.episode else { return LiveGuideText.detail(programme) }
        let label = LiveGuideText.episodeLabel(episode)
        if LiveSpoilers.covers(episode), PlayerSettings.shared.hidesEpisodeTitles { return label }
        return "\(label) · \(episode.title)"
    }

    /// Everything the covering depends on, read so a watcher hears of a
    /// change to any of it.
    static var spoilerSettings: String {
        let settings = PlayerSettings.shared
        return "\(settings.episodeSpoilerScope)|\(settings.episodeSpoilerContent)|\(settings.hidesEpisodeTitles)"
    }
}
#endif
