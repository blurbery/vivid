import Foundation

/// Hide Episode Spoilers, for the episodes Live shows.
///
/// A timetable doesn't say how far through a series the viewer is, so both
/// choices of the setting cover every episode not marked watched, as Home
/// does. Only an episode's own picture, name and description are covered. A
/// title's poster, backdrop and logo are never an episode's.
@MainActor
enum LiveSpoilers {
    static func covers(_ episode: LiveEpisode, settings: PlayerSettings = .shared) -> Bool {
        settings.episodeSpoilerScope != .off && !episode.isWatched
    }

    static func coversPicture(of episode: LiveEpisode, settings: PlayerSettings = .shared) -> Bool {
        covers(episode, settings: settings) && settings.episodeSpoilerContent.hidesImages
    }

    /// The episode's name, or its number when Hide Episode Titles Too
    /// covers it. A film's title is its own.
    static func title(of programme: LiveProgramme, settings: PlayerSettings = .shared) -> String {
        guard let episode = programme.episode else { return programme.title.title }
        if covers(episode, settings: settings), settings.hidesEpisodeTitles {
            return String(localized: "Episode \(String(episode.number))")
        }
        return episode.title
    }

    /// The description to show, or nil when it's covered or there isn't one.
    static func overview(of programme: LiveProgramme, settings: PlayerSettings = .shared) -> String? {
        guard let episode = programme.episode else { return programme.title.overview }
        if covers(episode, settings: settings), settings.episodeSpoilerContent.hidesDescriptions { return nil }
        return episode.overview ?? programme.title.overview
    }
}
