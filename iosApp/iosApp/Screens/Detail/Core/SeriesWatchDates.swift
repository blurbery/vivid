import Foundation
import Synchronization

/// When a series' episodes were watched, for `SeriesCarryOn`: a small request
/// or two, asked for beside the season list. Without an answer Play chooses
/// as it does without dates.
///
/// Emby and Jellyfin list the series' own episodes, the last played first.
/// Silo is asked for the profile's last watched episodes, and only when too
/// few of them are the series' own, for those of shows with its title.
enum SeriesWatchDates {
    static let limit = 50

    /// The longest anything waits for one answer. A server that takes longer
    /// isn't asked again for a while, so Play doesn't wait for it on every
    /// page: older Silo servers can take many seconds over a long history.
    static let longest: Duration = .seconds(2)

    /// Nil when the server couldn't be asked or didn't answer, within
    /// `longest` altogether, however many requests it takes.
    static func recent(seriesId: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async -> [SeriesCarryOn.Watch]? {
        let asking = Task { await ask(seriesId: seriesId, expectedAuth: expectedAuth) }
        return await withTaskCancellationHandler {
            defer { asking.cancel() }
            // A little over, so one slow request is noted as that first.
            return await first(asking, until: { try? await Task.sleep(for: longest + .milliseconds(100)) }) ?? nil
        } onCancel: {
            asking.cancel()
        }
    }

    private static func ask(seriesId: String, expectedAuth: CapturedOrdinaryRequestAuth?) async -> [SeriesCarryOn.Watch]? {
        let server = expectedAuth?.account.serverId ?? ServerRegistry.activeServerIDSnapshot ?? ""
        switch MediaServerProvider.forServerID(server) {
        case .silo:
            return await silo(seriesId: seriesId, server: server, expectedAuth: expectedAuth)
        case .jellyfin:
            return await answer(from: server) {
                guard let connection = try? await signedIn(expectedAuth, JellyfinConnection.current, JellyfinConnection.current(matching:)),
                      let user = connection.userID, let id = try? JellyfinConnection.id(seriesId),
                      let data = await connection.optionalData(
                        "/Items", query: nativeQuery(.jellyfin, seriesId: id).merging(["UserId": user]) { _, new in new })
                else { return nil }
                return nativeWatches(data, seriesId: seriesId)
            }
        case .emby:
            return await answer(from: server) {
                guard let connection = try? await signedIn(expectedAuth, EmbyConnection.current, EmbyConnection.current(matching:)),
                      let user = connection.userID, let id = try? EmbyConnection.id(seriesId),
                      let data = await connection.optionalData("/Users/\(user)/Items", query: nativeQuery(.emby, seriesId: id))
                else { return nil }
                return nativeWatches(data, seriesId: seriesId)
            }
        }
    }

    /// False while a server is left alone, so nothing waits for it.
    static func mayAnswer(_ server: String? = ServerRegistry.activeServerIDSnapshot) -> Bool {
        !slowServers.withLock { $0.isPaused(server ?? "", now: .now) }
    }

    /// One request's answer, within `longest`. `key` is what's left alone when
    /// it takes too long.
    private static func answer<Value: Sendable>(
        from key: String, _ ask: @escaping @Sendable () async -> Value?
    ) async -> Value? {
        guard mayAnswer(key) else { return nil }
        let asking = Task { await ask() }
        defer { asking.cancel() }
        if let answer = await first(asking, until: { try? await Task.sleep(for: longest) }) { return answer }
        if !Task.isCancelled { slowServers.withLock { $0.pause(key, now: .now) } }
        return nil
    }

    private static func signedIn<Connection>(
        _ expected: CapturedOrdinaryRequestAuth?, _ current: () async throws -> Connection,
        _ matching: (CapturedOrdinaryRequestAuth) async throws -> Connection
    ) async throws -> Connection {
        if let expected { return try await matching(expected) }
        return try await current()
    }

    // MARK: - Emby and Jellyfin

    /// Not limited to watched ones, as one left part-way counts too.
    static func nativeQuery(_ provider: MediaServerProvider, seriesId: String) -> [String: String] {
        var query = [
            "ParentId": seriesId, "Recursive": "true", "IncludeItemTypes": "Episode",
            "SortBy": "DatePlayed", "SortOrder": "Descending", "Limit": String(limit),
            "EnableUserData": "true", "EnableImages": "false", "EnableTotalRecordCount": "false",
        ]
        // Emby leaves the played date out of a list unless it's asked for.
        if provider == .emby { query["Fields"] = EmbyAdapter.lastPlayedField }
        return query
    }

    static func nativeWatches(_ data: Data, seriesId: String) -> [SeriesCarryOn.Watch] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["Items"] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let id = row["Id"] as? String, !id.isEmpty, row["SeriesId"] as? String == seriesId,
                  let season = row["ParentIndexNumber"] as? Int, let episode = row["IndexNumber"] as? Int,
                  let user = row["UserData"] as? [String: Any] else { return nil }
            let position = (user["PlaybackPositionTicks"] as? NSNumber)?.doubleValue ?? 0
            let isFinished = user["Played"] as? Bool ?? false
            guard isFinished || position > 0 else { return nil }
            return SeriesCarryOn.Watch(
                episodeId: id, season: season, episode: episode, lastEpisode: row["IndexNumberEnd"] as? Int,
                date: (user["LastPlayedDate"] as? String).flatMap(CalendarStore.serverDate),
                isFinished: isFinished, isInProgress: position > 0
            )
        }
    }

    // MARK: - Silo

    static let siloPath = "/api/v2/catalog/query"

    /// The last watched episodes, or those of shows called `title`. Silo has
    /// no rule for one series' ID.
    static func siloBody(title: String? = nil) -> Data {
        var rules: [[String: Any]] = [["field": "watched", "op": "is", "value": true]]
        if let title { rules.append(["field": "show_title", "op": "is", "value": title]) }
        let body: [String: Any] = [
            "type": "episode", "groups": [["match": "all", "rules": rules]],
            "sort": "date_viewed", "order": "desc", "limit": limit, "skip_total": true,
        ]
        return (try? JSONSerialization.data(withJSONObject: body, options: .sortedKeys)) ?? Data()
    }

    /// The plain list comes first: Silo reads it straight from the history,
    /// and a series someone is watching is nearly always in it. A server that
    /// doesn't know the title rule, or lists the show under another title,
    /// leaves the series without dates.
    private static func silo(seriesId: String, server: String,
                             expectedAuth: CapturedOrdinaryRequestAuth?) async -> [SeriesCarryOn.Watch]? {
        let recent = await answer(from: server) { () -> SiloRows? in
            do {
                return try await siloRows(siloBody(), seriesId: seriesId, expectedAuth: expectedAuth)
            } catch HTTPError.http(statusCode: let status, body: _) where [400, 404, 422, 501].contains(status) {
                // It can't answer this, so it isn't asked again for a while.
                slowServers.withLock { $0.pause(server, now: .now) }
                return nil
            } catch {
                return nil
            }
        }
        guard let recent, !Task.isCancelled else { return nil }
        if recent.isEnough { return recent.watches }
        guard let title = await siloTitle(recent.title, seriesId: seriesId, expectedAuth: expectedAuth) else { return nil }
        let own = await answer(from: server + "|show_title") {
            try? await siloRows(siloBody(title: title), seriesId: seriesId, expectedAuth: expectedAuth)
        }
        guard let own, own.isEnough, !own.watches.isEmpty else { return nil }
        return own.watches
    }

    private static func siloTitle(_ listed: String?, seriesId: String,
                                  expectedAuth: CapturedOrdinaryRequestAuth?) async -> String? {
        if let listed { return listed }
        if expectedAuth == nil {
            if let kept = await ResponseCache.shared.get(CacheKey.itemDetail(seriesId), as: ItemDetail.self) { return kept.title }
            return try? await MetadataRequestPool.shared.itemDetail(contentId: seriesId).title
        }
        return try? await VividAPI.shared.itemDetail(contentId: seriesId, expectedAuth: expectedAuth).title
    }

    private static func siloRows(_ body: Data, seriesId: String,
                                 expectedAuth: CapturedOrdinaryRequestAuth?) async throws -> SiloRows? {
        guard let response = try await HTTPClient.shared.optionalSiloV2Request(
            method: "POST", path: siloPath, body: body,
            quietStatuses: [400, 401, 403, 404, 422, 501], expectedAuth: expectedAuth
        ) else { return nil }
        return siloRows(response.data, seriesId: seriesId)
    }

    struct SiloRows: Equatable, Sendable {
        var watches: [SeriesCarryOn.Watch] = []
        /// The show's title as the server lists it.
        var title: String?
        /// The page says all it needs to: it has the two episodes finished
        /// last, or it's the whole history. With only one of a longer
        /// history, nothing says what was watched before it.
        var isEnough = false
    }

    static func siloRows(_ data: Data, seriesId: String) -> SiloRows? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["items"] as? [[String: Any]] else { return nil }
        var found = SiloRows()
        for row in rows where row["type"] as? String == "episode" && row["series_id"] as? String == seriesId {
            guard let id = row["content_id"] as? String, !id.isEmpty,
                  let season = row["season_number"] as? Int, let episode = row["episode_number"] as? Int else { continue }
            let viewed = (row["sort_metrics"] as? [String: Any])?["viewed_at"] as? String
            found.watches.append(SeriesCarryOn.Watch(episodeId: id, season: season, episode: episode,
                                                     date: viewed.flatMap(CalendarStore.serverDate)))
            if found.title == nil, let title = row["series_title"] as? String, !title.isEmpty { found.title = title }
        }
        let places = Set(found.watches.filter { $0.season > 0 }.map { [$0.season, $0.episode] })
        found.isEnough = places.count > 1 || rows.count < limit
        return found
    }

    /// The episodes a season's list leaves out, or nil when Silo has that list
    /// but didn't answer: then nothing says the season has ended. A server
    /// without the list has nothing to say about it.
    /// All of it is asked as one viewer, or not answered.
    static func siloMissing(season id: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async -> [SeriesCarryOn.Place]? {
        let tokens = TokenStore.shared
        let captured: CapturedOrdinaryRequestAuth?
        if let expectedAuth { captured = expectedAuth } else { captured = await tokens.captureOrdinaryRequestAuth() }
        guard let auth = captured else { return nil }
        let hasList = await SiloMissingEpisodes.shared.seasonList() != nil
        guard await tokens.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil else { return nil }
        guard hasList else { return [] }
        guard let profile = auth.profileId,
              let segment = SiloThemeMusic.pathSegment(id),
              let reply = try? await HTTPClient.shared.optionalSiloV2Exchange(
                method: "GET", path: "/api/v2/catalog/items/\(segment)/unavailable-episodes", expected: (auth.account, profile)),
              (200..<300).contains(reply.statusCode) else { return nil }
        return siloPlaces(reply.data)
    }

    static func siloPlaces(_ data: Data) -> [SeriesCarryOn.Place]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["items"] as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            guard let season = row["season_number"] as? Int, let episode = row["episode_number"] as? Int else { return nil }
            return .init(season: season, episode: episode)
        }
    }

    // MARK: - Waiting

    /// A task's answer, or nil when `limit` ends first. The task goes on:
    /// whoever started it stops it. Not a task group, which would wait for a
    /// request slow to cancel.
    static func first<Value: Sendable>(_ task: Task<Value, Never>,
                                       until limit: @escaping @MainActor @Sendable () async -> Void) async -> Value? {
        let (firsts, first) = AsyncStream<Value?>.makeStream()
        let answering = Task { first.yield(await task.value) }
        let waiting = Task { @MainActor in
            await limit()
            first.yield(nil)
        }
        defer {
            answering.cancel()
            waiting.cancel()
        }
        for await value in firsts { return value }
        return nil
    }

    struct SlowServers {
        private var pausedUntil: [String: ContinuousClock.Instant] = [:]

        func isPaused(_ server: String, now: ContinuousClock.Instant) -> Bool {
            pausedUntil[server].map { $0 > now } ?? false
        }

        mutating func pause(_ server: String, now: ContinuousClock.Instant) {
            pausedUntil[server] = now.advanced(by: .seconds(10 * 60))
        }
    }

    private static let slowServers = Mutex(SlowServers())
}
