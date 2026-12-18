#if os(iOS)
import Foundation

/// The caller saves one snapshot per server and profile, only after notifications succeed.
@MainActor
enum EpisodeAvailability {
    private struct Season: Codable, Hashable {
        let seriesID: String
        let number: Int
    }

    private struct Target: Codable {
        enum Status: String, Codable { case unknown, waiting, finished }
        let season: Season
        let episode: Int
        var day: Date
        var lastCheck: Date = .distantPast
        var status: Status = .unknown
    }

    static func scan(previous: Data?, auth: CapturedOrdinaryRequestAuth) async -> (Data, [AvailabilityHit], Bool)? {
        guard await isCurrent(auth) else { return nil }
        let calendar = CalendarStore.shared
        await calendar.loadUpcoming()
        guard await isCurrent(auth) else { return nil }
        let result = await update(
            previous: previous, upcoming: calendar.upcomingIsCurrent ? calendar.upcoming : [], now: Date(),
            episodes: { series, season in
                try await VividAPI.shared.episodes(seriesId: series, seasonNumber: season, expectedAuth: auth).episodes
            },
            seasonNumbers: { series in
                try await VividAPI.shared.seasons(seriesId: series, expectedAuth: auth).seasons.map(\.seasonNumber)
            },
            verifyEmptyFiles: MediaServerProvider.forServerID(auth.account.serverId).usesNativeUser,
            verify: { try await check($0, auth: auth) }
        )
        guard await isCurrent(auth), let (state, hits, retry) = result else { return nil }
        return (state, hits, retry || calendar.upcomingFailed || calendar.upcomingReadIncomplete)
    }

    /// Upcoming stops listing yesterday's episodes. Keep looking for late arrivals
    /// for a fortnight. A date correction updates the same numbered episode.
    static func update(
        previous: Data?, upcoming: [UpcomingEpisode], now: Date,
        episodes: (String, Int) async throws -> [EpisodeListItem],
        seasonNumbers: (String) async throws -> [Int] = { _ in throw URLError(.badServerResponse) },
        verifyEmptyFiles: Bool = false,
        verify: (AvailabilityHit) async throws -> Bool
    ) async -> (Data, [AvailabilityHit], Bool)? {
        let span: TimeInterval = 14 * 24 * 60 * 60
        var targets = previous.flatMap { try? JSONDecoder().decode([Target].self, from: $0) } ?? []
        for item in upcoming where abs(item.day.timeIntervalSince(now)) <= span {
            guard let number = item.season, number >= 0, let episode = item.number, episode > 0,
                  validID(item.seriesContentId) else { continue }
            let season = Season(seriesID: item.seriesContentId, number: number)
            if let index = targets.firstIndex(where: { $0.season == season && $0.episode == episode }) {
                targets[index].day = item.day
            } else {
                targets.append(Target(season: season, episode: episode, day: item.day))
            }
        }
        targets.removeAll { abs($0.day.timeIntervalSince(now)) > span }
        let pending = targets.indices.filter { targets[$0].status != .finished }
        let seasons = Dictionary(grouping: pending) { targets[$0].season }
        // Bound foreground work and rotate even when one server lookup fails.
        let ordered = seasons.values.sorted {
            let lhs = targets[$0[0]], rhs = targets[$1[0]]
            return (lhs.lastCheck, lhs.day, lhs.season.seriesID) < (rhs.lastCheck, rhs.day, rhs.season.seriesID)
        }
        var hits: [AvailabilityHit] = []
        var retry = false
        for indices in ordered.prefix(8) {
            guard !Task.isCancelled else { return nil }
            let season = targets[indices[0]].season
            for index in indices { targets[index].lastCheck = now }
            let rows: [EpisodeListItem]
            do {
                rows = try await episodes(season.seriesID, season.number)
            } catch HTTPError.http(404, _) {
                // A missing season can mean a future premiere, but a 404 alone
                // can also mean the series is inaccessible to this profile.
                guard !Task.isCancelled, let listed = try? await seasonNumbers(season.seriesID), !listed.contains(season.number) else {
                    retry = true
                    continue
                }
                rows = []
            } catch {
                retry = true
                continue
            }
            for index in indices {
                let target = targets[index]
                let matches = rows.filter { $0.seasonNumber == season.number && $0.episodeNumber == target.episode }
                if matches.contains(where: { $0.userData?.played == true }) {
                    targets[index].status = .finished
                    continue
                }
                // A list with no file information needs watch details. Only
                // arm the alert when every copy is confirmed unavailable.
                var unknown = false
                for row in matches where verifyEmptyFiles || row.files?.isEmpty != true {
                    guard !Task.isCancelled else { return nil }
                    let hit = AvailabilityHit(contentID: row.contentId, seriesID: season.seriesID,
                                              season: season.number, episode: target.episode)
                    do {
                        guard try await verify(hit) else { continue }
                    } catch {
                        unknown = true
                        continue
                    }
                    if target.status == .waiting { hits.append(hit) }
                    targets[index].status = .finished
                    break
                }
                if targets[index].status != .finished {
                    if unknown { retry = true }
                    else { targets[index].status = .waiting }
                }
            }
        }
        guard let data = try? JSONEncoder().encode(targets) else { return nil }
        return (data, hits, retry)
    }

    private static func validID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && !id.contains(where: { "/\\?#%".contains($0) || $0.isWhitespace })
    }

    private static func isCurrent(_ auth: CapturedOrdinaryRequestAuth) async -> Bool {
        guard !Task.isCancelled else { return false }
        return await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil
    }

    /// Ask for fresh playback metadata under the captured identity without
    /// creating a playback session or touching playback progress.
    static func playable(_ hit: AvailabilityHit, auth: CapturedOrdinaryRequestAuth) async -> Bool {
        (try? await check(hit, auth: auth)) == true
    }

    /// Failed reads and mismatched identities cannot establish an absence.
    static func check(_ hit: AvailabilityHit, auth: CapturedOrdinaryRequestAuth) async throws -> Bool {
        guard validID(hit.contentID), await isCurrent(auth) else { throw CancellationError() }
        let detail = try await VividAPI.shared.watchDetail(contentId: hit.contentID, expectedAuth: auth)
        guard await isCurrent(auth) else { throw CancellationError() }
        let provider = MediaServerProvider.forServerID(auth.account.serverId)
        guard sameItem(hit, detail: detail), !provider.usesNativeUser || detail.nativePlaybackAllowed != nil else {
            throw URLError(.badServerResponse)
        }
        return matches(hit, detail: detail, provider: provider)
    }

    static func matches(_ hit: AvailabilityHit, detail: WatchDetail, provider: MediaServerProvider) -> Bool {
        sameItem(hit, detail: detail) && !detail.versions.isEmpty
            && (!provider.usesNativeUser || detail.nativePlaybackAllowed == true)
    }

    private static func sameItem(_ hit: AvailabilityHit, detail: WatchDetail) -> Bool {
        guard detail.contentId == hit.contentID else { return false }
        if let series = hit.seriesID {
            return detail.type == "episode" && detail.seriesId == series && hit.season != nil && hit.episode != nil
                && detail.seasonNumber == hit.season && detail.episodeNumber == hit.episode
        }
        return detail.type == "movie" && hit.season == nil && hit.episode == nil
    }
}
#endif
