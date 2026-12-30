import Foundation

/// Resolve a series to one episode without starting a playback session or
/// warming the rest of the series. Every read belongs to the original viewer.
@MainActor
enum MovieChoiceEpisode {
    static func resolve(series: ItemDetail, auth: CapturedOrdinaryRequestAuth) async throws -> ItemDetail? {
        guard series.type == "series", !series.contentId.isEmpty, series.userData?.played != true else { return nil }
        try Task.checkCancellation()
        let response = try await VividAPI.shared.seasons(seriesId: series.contentId, expectedAuth: auth)
        let listed = response.seasons.sortedForDisplay()
        let lists = SeasonLists { number in
            try await VividAPI.shared.episodes(seriesId: series.contentId, seasonNumber: number, expectedAuth: auth).episodes
        }
        if SeriesCarryOn.isWorthAsking(listed),
           let dates = await SeriesWatchDates.recent(seriesId: series.contentId, expectedAuth: auth),
           let carryOn = await SeriesCarryOn.findInTime(dates, seasons: listed, unavailable: SeriesCarryOn.siloUnavailable(as: auth),
                                                        page: { await lists.page($0) }) {
            // The series page offers this one. An episode watched before is
            // a rewatch, which isn't something to suggest.
            return try await unwatchedDetail(carryOn, series: series, auth: auth)
        }
        try Task.checkCancellation()
        let regular = listed.filter {
            $0.seasonNumber > 0 && $0.isSpecials != true && $0.userData?.played != true
        }
        guard let season = ItemDetailViewModel().preferredInitialSeason(seasons: regular) else { return nil }

        // Emby can omit season counts. Only advance past a page we actually
        // know is finished, and never scan an entire long-running show.
        var completed = Set(response.seasons.compactMap { row -> Int? in
            guard row.seasonNumber > 0, row.isSpecials != true, row.userData?.played == true else { return nil }
            return row.seasonNumber
        })
        for current in regular.drop(while: { $0.seasonNumber != season.seasonNumber }).prefix(2) {
            let number = current.seasonNumber
            try Task.checkCancellation()
            let page: [EpisodeListItem]
            if let read = lists.pages[number] {
                page = read
            } else {
                page = try await VividAPI.shared.episodes(
                    seriesId: series.contentId, seasonNumber: number, expectedAuth: auth
                ).episodes
            }
            guard let row = candidate(in: page, season: number) else {
                guard isComplete(page, season: number) else { return nil }
                completed.insert(number)
                continue
            }
            if row.userData?.isInProgress != true, !hasEarlierSeasons(before: number, completed: completed) {
                return nil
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

    private static func unwatchedDetail(_ next: SeriesCarryOn, series: ItemDetail,
                                        auth: CapturedOrdinaryRequestAuth) async throws -> ItemDetail? {
        guard !next.isRewatch else { return nil }
        try Task.checkCancellation()
        let detail = try await VividAPI.shared.itemDetail(contentId: next.episodeId, expectedAuth: auth)
        try Task.checkCancellation()
        guard detail.type == "episode", detail.contentId == next.episodeId, detail.seriesId == series.contentId,
              detail.seasonNumber == next.season, detail.episodeNumber == next.episode,
              detail.isSpecials != true, detail.userData?.played != true else { return nil }
        return detail
    }

    static func hasEarlierSeasons(before number: Int, completed: Set<Int>) -> Bool {
        number > 0 && completed.filter { $0 > 0 && $0 < number }.count == number - 1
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
