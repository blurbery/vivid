import Foundation

/// Resolve a series to one episode without starting a playback session or
/// warming the rest of the series. Every read belongs to the original viewer.
@MainActor
enum MovieChoiceEpisode {
    static func resolve(series: ItemDetail, auth: CapturedOrdinaryRequestAuth) async throws -> ItemDetail? {
        guard series.type == "series", !series.contentId.isEmpty, series.userData?.played != true else { return nil }
        try Task.checkCancellation()
        let response = try await VividAPI.shared.seasons(seriesId: series.contentId, expectedAuth: auth)
        let regular = response.seasons.sortedForDisplay().filter {
            $0.seasonNumber > 0 && $0.isSpecials != true && $0.userData?.played != true
        }
        guard let season = ItemDetailViewModel().preferredInitialSeason(seasons: regular) else { return nil }

        // Emby can omit season counts. Only advance past a page we actually
        // know is finished, and never scan an entire long-running show.
        for current in regular.drop(while: { $0.seasonNumber != season.seasonNumber }).prefix(2) {
            let number = current.seasonNumber
            guard number - season.seasonNumber <= 1 else { return nil }
            try Task.checkCancellation()
            let page = try await VividAPI.shared.episodes(
                seriesId: series.contentId, seasonNumber: number, expectedAuth: auth
            )
            guard let row = candidate(in: page.episodes, season: number) else {
                guard !page.episodes.isEmpty, page.episodes.allSatisfy({
                    $0.seasonNumber == number && $0.userData?.played == true
                }) else { return nil }
                continue
            }
            if number > 1, row.episodeNumber == 1, row.userData?.isInProgress != true,
               number == season.seasonNumber {
                guard response.seasons.contains(where: {
                    $0.seasonNumber == number - 1 && $0.isSpecials != true && $0.userData?.played == true
                }) else { return nil }
            }
            try Task.checkCancellation()
            let detail = try await VividAPI.shared.itemDetail(contentId: row.contentId, expectedAuth: auth)
            try Task.checkCancellation()
            guard detail.type == "episode", detail.contentId == row.contentId,
                  detail.seriesId == series.contentId, detail.seasonNumber == number,
                  detail.episodeNumber == row.episodeNumber, detail.isSpecials != true,
                  detail.userData?.played != true else { return nil }
            return detail
        }
        return nil
    }

    static func candidate(in episodes: [EpisodeListItem], season: Int) -> EpisodeListItem? {
        guard season > 0 else { return nil }
        let ordered = episodes.filter { $0.seasonNumber == season && $0.episodeNumber > 0 }
            .sorted { $0.episodeNumber < $1.episodeNumber }
        #if os(tvOS)
        let next = TVDetailPlaybackRules.nextUpEpisode(in: ordered)
        #else
        let next = MobileDetailSession.defaultEpisode(ordered)
        #endif
        // The detail screen permits replay of a completed season. Discovery
        // must not restart it or skip a missing episode to offer a later one.
        guard let next, !next.contentId.isEmpty, next.userData?.played != true else { return nil }
        if next.userData?.isInProgress != true, next.episodeNumber > 1 {
            guard ordered.contains(where: {
                $0.episodeNumber == next.episodeNumber - 1 && $0.userData?.played == true
            }) else { return nil }
        }
        return next
    }
}
