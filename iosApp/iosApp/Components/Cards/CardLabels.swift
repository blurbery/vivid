import Foundation

/// The year line under a series poster: "2021 - Present" while it's still
/// airing, "2005 - 2017" once it has ended in a later year, otherwise the
/// year alone, as Emby's own apps show it. A series in production or
/// upcoming hasn't ended, so it reads "Present" once it has aired past its
/// first year. Other titles show their year.
func seriesYearCaption(type: String, year: Int?, showStatus: String?, endDate: String?, now: Date = Date()) -> String? {
    guard let year else { return nil }
    guard type == "series" else { return String(year) }
    let status = showStatus?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    let endYear = endDate.flatMap { Int($0.prefix(4)) }
    let airedLater = endYear.map { $0 > year } ?? false
    let notEnded = ["in production", "in_production", "upcoming"].contains(status)
    if ["continuing", "returning", "returning series"].contains(status)
        || (notEnded && airedLater && hasAired(endDate, now: now)) {
        return String(localized: "\(String(year)) - Present", comment: "Year line under a series poster that is still airing, e.g. 2021 - Present")
    }
    if !notEnded, let endYear, airedLater {
        return "\(year) - \(endYear)"
    }
    return String(year)
}

/// Whether a server's air date is today or earlier. Silo sends a series'
/// premiere as its last air date until an episode has aired.
func hasAired(_ date: String?, now: Date = Date()) -> Bool {
    guard let day = date?.prefix(10), day.count == 10 else { return false }
    let today = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: now)
    return day <= String(format: "%04d-%02d-%02d", today.year ?? 0, today.month ?? 0, today.day ?? 0)
}

extension BrowseItem {
    /// Silo sends the newest aired episode's date; Emby and Jellyfin send the
    /// series' end date.
    var posterYearCaption: String? {
        seriesYearCaption(type: type, year: year, showStatus: showStatus, endDate: endDate ?? lastAirDate)
    }

    /// Only Emby and Jellyfin's playlists and favourites put episodes in a
    /// poster grid.
    var isEpisode: Bool { type.lowercased() == "episode" }

    /// A poster card's title: an episode shows its series' title, as Home's
    /// episode cards do.
    var posterTitle: String {
        guard isEpisode, let series = EpisodeCardCaption.ownTitle(seriesTitle) else { return title }
        return series
    }

    /// A poster card's second line: an episode's "S3 E7 · Title" in the
    /// year's place.
    var posterCaption: String? {
        isEpisode ? EpisodeCardCaption.statusCardLine(for: self) : posterYearCaption
    }
}

/// What VoiceOver reads for a poster card.
func mediaCardAccessibilityLabel(title: String, episodeLabel: String?, year: String?, isWatched: Bool) -> String {
    var parts = [title]
    if let episodeLabel, !episodeLabel.isEmpty { parts.append(episodeLabel) }
    if let year, !year.isEmpty { parts.append(year) }
    if isWatched { parts.append(String(localized: "Watched", comment: "Spoken status of a watched title")) }
    return parts.joined(separator: ", ")
}

/// What VoiceOver reads for an episode in a season rail.
func episodeRailAccessibilityLabel(
    seasonNumber: Int,
    episodeNumber: Int,
    title: String?,
    metadata: String?,
    isCurrent: Bool,
    isPlayed: Bool
) -> String {
    var parts = [EpisodeCardCaption.spokenPosition(season: seasonNumber, episode: episodeNumber)]
    if let title = EpisodeCardCaption.ownTitle(title) { parts.append(title) }
    if let metadata, !metadata.isEmpty { parts.append(metadata) }
    if isCurrent {
        parts.append(String(localized: "Now viewing", comment: "Spoken status of the episode whose page is open"))
    }
    if isPlayed { parts.append(String(localized: "Watched", comment: "Spoken status of a watched title")) }
    return parts.joined(separator: ", ")
}

/// The episode code and title cards show under episode artwork.
enum EpisodeCardCaption {
    /// An episode's own title, counting a blank or whitespace-only one as
    /// none. The detail pages' episode cards fall back to the episode
    /// number without one, on iPhone, iPad and the Apple TV rail and shelf,
    /// and VoiceOver reads them the same way. Home's cards leave a blank
    /// title out of their caption and show the code on its own instead.
    static func ownTitle(_ title: String?) -> String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        return title
    }

    private static func code(season: Int, episode: Int) -> String {
        let seasonText = String(format: "%02ld", season)
        let episodeText = String(format: "%02ld", episode)
        return String(
            localized: "S\(seasonText)E\(episodeText)",
            comment: "Episode code with zero-padded season and episode numbers, e.g. S01E02"
        )
    }

    static func isEpisode(_ item: SectionItem) -> Bool {
        item.type.lowercased() == "episode"
    }

    private static func code(for item: SectionItem) -> String? {
        guard isEpisode(item), let season = item.seasonNumber, let episode = item.episodeNumber else { return nil }
        return code(season: season, episode: episode)
    }

    /// The episode's own title, unless it only repeats the series title.
    static func episodeTitle(for item: SectionItem) -> String? {
        guard isEpisode(item) else { return nil }
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        if let series = item.seriesTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           series.caseInsensitiveCompare(title) == .orderedSame {
            return nil
        }
        return title
    }

    /// The line under the series name on a Home card with the status row:
    /// "S3 E7 · These Fragile Lives", the numbers unpadded. An episode with
    /// no title of its own shows "S3 E7", and one missing a number keeps
    /// the other. Nil for anything but an episode, and for an episode with
    /// neither a number nor a title.
    static func statusCardLine(for item: SectionItem) -> String? {
        guard isEpisode(item) else { return nil }
        return statusLine(season: item.seasonNumber, episode: item.episodeNumber, title: episodeTitle(for: item))
    }

    /// The same line for an episode in a poster grid (Emby and Jellyfin's
    /// playlists and favourites), under its series' title.
    static func statusCardLine(for item: BrowseItem) -> String? {
        guard item.isEpisode else { return nil }
        return statusLine(season: item.seasonNumber, episode: item.episodeNumber, title: episodeTitle(for: item))
    }

    private static func statusLine(season: Int?, episode: Int?, title: String?) -> String? {
        var code: [String] = []
        if let season {
            code.append(String(localized: "S\(String(season))", comment: "Season number in an episode code, e.g. S1"))
        }
        if let episode {
            code.append(String(localized: "E\(String(episode))", comment: "Episode number in an episode code, e.g. E2"))
        }
        let codeText = code.joined(separator: " ")
        let parts = [codeText.isEmpty ? nil : codeText, title].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    /// A poster-grid episode's own title, unless it only repeats the series
    /// title.
    static func episodeTitle(for item: BrowseItem) -> String? {
        guard item.isEpisode, let title = ownTitle(item.title) else { return nil }
        if let series = ownTitle(item.seriesTitle), series.caseInsensitiveCompare(title) == .orderedSame {
            return nil
        }
        return title
    }

    static func accessibilityLabel(for item: BrowseItem) -> String? {
        guard item.isEpisode else { return nil }
        var parts: [String] = []
        if let season = item.seasonNumber, let episode = item.episodeNumber {
            parts.append(spokenPosition(season: season, episode: episode))
        }
        if let title = episodeTitle(for: item) { parts.append(title) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func line(for item: SectionItem) -> String? {
        let parts = [code(for: item), episodeTitle(for: item)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }

    static func accessibilityLabel(for item: SectionItem) -> String? {
        guard isEpisode(item) else { return nil }
        var parts: [String] = []
        if let season = item.seasonNumber, let episode = item.episodeNumber {
            parts.append(spokenPosition(season: season, episode: episode))
        }
        if let title = episodeTitle(for: item) { parts.append(title) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    fileprivate static func spokenPosition(season: Int, episode: Int) -> String {
        let episodeText = String(episode)
        if season == 0 {
            return String(
                localized: "Specials, Episode \(episodeText)",
                comment: "Spoken episode position in the specials season"
            )
        }
        let seasonText = String(season)
        return String(localized: "Season \(seasonText), Episode \(episodeText)", comment: "Spoken episode position")
    }
}
