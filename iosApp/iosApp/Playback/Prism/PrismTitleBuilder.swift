import Foundation

/// Builds the canonical `PrismTitle` for an item playing on this device,
/// from the server's own metadata.
enum PrismTitleBuilder {
    /// The title for a playing item. For an episode the provider IDs and
    /// year are its series', read from the series' details. Returns nil for
    /// anything that isn't a movie or an episode, such as a trailer.
    static func title(for watch: WatchDetail, durationSeconds: Double?) async -> PrismTitle? {
        switch watch.type.lowercased() {
        case "movie":
            let detail = try? await MetadataRequestPool.shared.itemDetail(contentId: watch.contentId)
            return movie(title: watch.title, year: watch.year ?? detail?.year, ids: detail, durationSeconds: durationSeconds)
        case "episode":
            guard let seriesId = watch.seriesId, !seriesId.isEmpty else { return nil }
            let series = try? await MetadataRequestPool.shared.itemDetail(contentId: seriesId)
            return episode(
                title: watch.title, seriesTitle: watch.seriesTitle ?? series?.title,
                season: watch.seasonNumber, episode: watch.episodeNumber,
                series: series, durationSeconds: durationSeconds
            )
        default:
            return nil
        }
    }

    static func movie(title: String, year: Int?, ids: ItemDetail?, durationSeconds: Double?) -> PrismTitle? {
        let built = PrismTitle(
            mediaType: .movie, tmdbId: ids?.tmdbId, imdbId: ids?.imdbId, tvdbId: ids?.tvdbId,
            title: title, year: year, durationSeconds: durationSeconds
        ).sanitised()
        return built.isResolvable ? built : nil
    }

    static func episode(
        title: String, seriesTitle: String?, season: Int?, episode: Int?,
        series: ItemDetail?, durationSeconds: Double?
    ) -> PrismTitle? {
        let built = PrismTitle(
            mediaType: .episode, tmdbId: series?.tmdbId, imdbId: series?.imdbId, tvdbId: series?.tvdbId,
            seasonNumber: season, episodeNumber: episode, title: title, seriesTitle: seriesTitle,
            year: series?.year, durationSeconds: durationSeconds
        ).sanitised()
        return built.isResolvable ? built : nil
    }
}
