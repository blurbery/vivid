import Foundation

/// Hide on Home Too, for the episodes on Home's cards and in its Spotlight.
///
/// Home's rows don't say how far through a series the viewer is, so this
/// works only with All Unwatched and covers any episode not marked watched.
/// Only an episode's own still is covered. Continue Watching and Next Up
/// normally show the series background, which stays as it is.
enum HomeEpisodeSpoilers {
    /// The Home switch is read first, so while it's off a card observes
    /// nothing else here. `played` is the card's own mark, when it can be
    /// ahead of the server's.
    static func covers(_ item: SectionItem, played: Bool? = nil, settings: PlayerSettings = .shared) -> Bool {
        settings.hidesSpoilersOnHome && EpisodeCardCaption.isEpisode(item) && !(played ?? item.userState?.played ?? false)
    }

    /// Whether a card showing `url` for `item` blurs it.
    @MainActor
    static func coversArtwork(
        _ url: String, of item: SectionItem, played: Bool? = nil, settings: PlayerSettings = .shared
    ) -> Bool {
        covers(item, played: played, settings: settings) && settings.episodeSpoilerContent.hidesImages
            && isEpisodeStill(url, of: item, provider: MediaServerProvider.active)
    }

    static func hidesTitle(of item: SectionItem, played: Bool? = nil, settings: PlayerSettings = .shared) -> Bool {
        covers(item, played: played, settings: settings) && settings.hidesEpisodeTitles
    }

    static func hidesOverview(of item: SectionItem, settings: PlayerSettings = .shared) -> Bool {
        covers(item, settings: settings) && settings.episodeSpoilerContent.hidesDescriptions
    }

    /// Whether `url` is the episode's own still rather than its series' or
    /// season's artwork. Emby and Jellyfin name the item an image belongs to
    /// in its link. Newer Silo servers say so beside the link; an older one
    /// sends the still as the backdrop and the season or series poster as
    /// the poster.
    static func isEpisodeStill(_ url: String, of item: SectionItem, provider: MediaServerProvider) -> Bool {
        guard !url.isEmpty else { return false }
        switch provider {
        case .silo:
            if url == item.seriesBackdropUrl { return false }
            if url == item.backdropUrl { return item.backdropIsEpisodeStill ?? true }
            if url == item.posterUrl { return item.posterIsEpisodeStill ?? false }
            return false
        case .emby, .jellyfin:
            return url.contains("/Items/\(item.contentId)/Images/")
        }
    }

    /// The text a card shows. With Hide Episode Titles Too, a covered
    /// episode takes its series' title, which the captions leave out, so the
    /// card reads "S3 E7". For text only: opening or playing a card still
    /// uses the real item.
    static func captioned(_ item: SectionItem, played: Bool? = nil, settings: PlayerSettings = .shared) -> SectionItem {
        guard hidesTitle(of: item, played: played, settings: settings) else { return item }
        var shown = item
        shown.title = item.seriesTitle
            ?? item.episodeNumber.map { String(localized: "Episode \(String($0))") } ?? ""
        return shown
    }

    /// Whether a Spotlight slide would show the episode's own still. Checks
    /// the setting first, so a slide doesn't watch the series lookups for it.
    @MainActor
    static func coversSpotlightStill(of item: SectionItem) -> Bool {
        covers(item) && coversArtwork(HomeSeriesBackdrops.shared.art(for: item).url, of: item)
    }

    /// A Spotlight slide's artwork: Home's usual choice, or the poster in
    /// place of a covered still, and nothing when the poster is one too.
    @MainActor
    static func spotlightArt(for item: SectionItem) -> (url: String, thumbhash: String?) {
        let art = HomeSeriesBackdrops.shared.art(for: item)
        guard coversArtwork(art.url, of: item) else { return art }
        guard let poster = item.posterUrl, !coversArtwork(poster, of: item) else { return ("", nil) }
        return (poster, item.posterThumbhash)
    }
}
