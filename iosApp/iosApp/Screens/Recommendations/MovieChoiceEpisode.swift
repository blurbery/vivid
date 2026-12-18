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
            if number > season.seasonNumber {
                let completed = Set(response.seasons.compactMap { row -> Int? in
                    guard row.seasonNumber > season.seasonNumber, row.seasonNumber < number,
                          row.isSpecials != true, row.userData?.played == true else { return nil }
                    return row.seasonNumber
                })
                guard completed.count == number - season.seasonNumber - 1 else { return nil }
            }
            try Task.checkCancellation()
            let page = try await VividAPI.shared.episodes(
                seriesId: series.contentId, seasonNumber: number, expectedAuth: auth
            )
            guard let row = candidate(in: page.episodes, season: number) else {
                guard isComplete(page.episodes, season: number) else { return nil }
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

    private static func regularRows(_ episodes: [EpisodeListItem], season: Int) -> [EpisodeListItem] {
        episodes.filter { season > 0 && $0.seasonNumber == season && $0.episodeNumber > 0 }
    }

    static func isComplete(_ episodes: [EpisodeListItem], season: Int) -> Bool {
        let rows = regularRows(episodes, season: season)
        let numbers = Set(rows.map(\.episodeNumber))
        return !numbers.isEmpty && numbers.max() == numbers.count && rows.allSatisfy { $0.userData?.played == true }
    }

    static func candidate(in episodes: [EpisodeListItem], season: Int) -> EpisodeListItem? {
        let regular = regularRows(episodes, season: season)
        let ordered = regular.filter { $0.userData?.played != true }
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
            let earlier = regular.filter { $0.episodeNumber < next.episodeNumber && $0.userData?.played == true }
            guard Set(earlier.map(\.episodeNumber)).count == next.episodeNumber - 1 else { return nil }
        }
        return next
    }
}
