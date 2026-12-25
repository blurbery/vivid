#if os(iOS)
import Foundation

/// A request appearing at the top of My Requests is not evidence that the
/// library lacked a copy. Only arm after a successful negative observation.
struct RequestAlertSnapshot: Codable {
    let source: String
    var cursor: String?
    var offset = 0
    var anchor: String?
    var waiting = Set<String>()
    var finished = Set<String>()
    var seen: [String: Date] = [:]
    var progress: [String: Lookup] = [:]
    /// Requests seen before anyone declined them, and those whose decline has
    /// been dealt with. `waiting` can't stand in for the first: an earlier
    /// version filled it too, and a request declined before this version first
    /// ran stays silent. Optional, because earlier versions saved none of these.
    var undeclined: Set<String>?
    var declined: Set<String>?
    /// When declines were first watched for in this source.
    var declinesSince: Date?

    struct Lookup: Codable {
        var searchOffset = 0
        var boundary: String?
        var examined: Set<String>?
        var series: String?
        var seasonList: [Int]?
        var episodeList: [AvailabilityHit]?
        var seasonIndex = 0
        var episodeIndex = 0
    }

    mutating func observe(_ key: String, playable: Bool) -> Bool {
        guard !finished.contains(key) else { return false }
        guard playable else {
            waiting.insert(key)
            return false
        }
        finished.insert(key)
        return waiting.remove(key) != nil
    }

    /// True once for each request declined since declines were first watched
    /// for: one seen before that, or one made after it. A request without a
    /// date of its own carries the time it was read, so a date from
    /// `checkStarted` on isn't one to go by.
    mutating func observe(_ key: String, isDeclined: Bool, createdAt: Date, checkStarted: Date) -> Bool {
        let since = declinesSince ?? checkStarted
        declinesSince = since
        guard declined?.contains(key) != true else { return false }
        guard isDeclined else {
            undeclined = (undeclined ?? []).union([key])
            return false
        }
        let wasSeen = undeclined?.remove(key) != nil
        // Perhaps made while this check read the list, so the next one
        // decides. The first check leaves nothing: it was declined already.
        if !wasSeen, createdAt >= checkStarted, since < checkStarted { return false }
        declined = (declined ?? []).union([key])
        return wasSeen || (createdAt > since && createdAt < checkStarted)
    }

    mutating func prune(now: Date) {
        seen = seen.filter { now.timeIntervalSince($0.value) < 90 * 86400 }
        waiting.formIntersection(seen.keys)
        finished.formIntersection(seen.keys)
        progress = progress.filter { seen[$0.key] != nil }
        undeclined?.formIntersection(seen.keys)
        // A forgotten decline would look new again. It was made before it was
        // last seen, so only requests made since then can still be new.
        if let known = declined, !known.isSubset(of: seen.keys) {
            declined = known.intersection(seen.keys)
            let cutoff = now.addingTimeInterval(-90 * 86400)
            declinesSince = max(declinesSince ?? cutoff, cutoff)
        }
    }
}

@MainActor
enum RequestAlertScanner {
    static var sourcePending: Bool {
        if MediaRequestsSource.backend == .seerr { return false }
        return pending(provider: MediaServerProvider.forServerID(ServerRegistry.shared.activeServerId),
                status: RequestsFeatureStore.shared.availability)
    }

    nonisolated static func pending(provider: MediaServerProvider, status: RequestsFeatureStore.Availability) -> Bool {
        provider == .silo && (status == .unknown || status == .failed)
    }

    static var sourceID: String? {
        guard !sourcePending else { return nil }
        switch MediaRequestsSource.backend {
        case .silo: return EpisodeAirNotifications.shortHash("silo")
        case .seerr: return EpisodeAirNotifications.shortHash(MediaRequestsSource.identity)
        case nil: return nil
        }
    }

    typealias Result = (Data, [AvailabilityHit], Bool)

    static func scan(previous: Data?, auth: CapturedOrdinaryRequestAuth) async -> Result? {
        guard let source = sourceID else { return nil }
        let identity = MediaRequestsSource.identity
        func current() async -> Bool {
            await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil
                && identity == MediaRequestsSource.identity && source == sourceID && !Task.isCancelled
        }
        guard await current() else { return nil }
        let result = await scan(previous: previous, source: source, page: { cursor in
            try await MediaRequestsSource.myRequests(cursor: cursor)
        }, lookup: { request, progress in
            guard await current() else { throw CancellationError() }
            return try await resolve(request, progress: &progress, library: .live(auth), passes: 3)
        })
        guard await current() else { return nil }
        return result
    }

    /// Resume at the next request even if newer requests have moved it down.
    /// The numeric offset is a fallback if that request was cancelled.
    static func scan(
        previous: Data?, source: String, page: @MainActor (String?) async throws -> MyMediaRequestsPage,
        lookup: @MainActor (MediaRequest, inout RequestAlertSnapshot.Lookup) async throws -> Resolution
    ) async -> Result? {
        var state = previous.flatMap { try? JSONDecoder().decode(RequestAlertSnapshot.self, from: $0) }
            ?? RequestAlertSnapshot(source: source)
        if state.source != source { state = RequestAlertSnapshot(source: source) }
        let list: MyMediaRequestsPage
        let started = Date()
        do {
            list = try await page(state.cursor)
        } catch {
            guard state.cursor != nil, !Task.isCancelled else { return nil }
            state.cursor = nil
            state.anchor = nil
            state.offset = 0
            guard let data = try? JSONEncoder().encode(state) else { return nil }
            return (data, [], true)
        }
        let keys = list.requests.map { item in
            EpisodeAirNotifications.shortHash("\(item.request.mediaType.rawValue):\(item.request.tmdbId):\(item.id)")
        }
        let now = Date()
        state.prune(now: now)
        // Watching starts with the first list read, even an empty one, so a
        // request made and declined before the next check is still told.
        if state.declinesSince == nil { state.declinesSince = started }
        if let anchor = state.anchor, let index = keys.firstIndex(of: anchor) { state.offset = index }
        var hits: [AvailabilityHit] = []
        // The page itself says what was declined, so all of it is read now.
        for (row, key) in zip(list.requests, keys) where watchesForDecline(row) {
            state.seen[key] = now
            guard state.observe(key, isDeclined: row.request.outcome == .declined, createdAt: row.request.createdAt,
                                checkStarted: started) else { continue }
            hits.append(AvailabilityHit(contentID: key, seriesID: nil, season: nil, episode: nil,
                                        requestedTMDbID: row.request.tmdbId, requestKey: "declined:" + key,
                                        title: row.hasTitle ? row.request.title : nil,
                                        requesterID: row.request.requestedByProfileId, isDeclined: true))
        }
        var retry = false
        var budget = 4
        for index in list.requests.indices.dropFirst(state.offset) {
            guard !Task.isCancelled else { return nil }
            let row = list.requests[index]
            let key = keys[index]
            state.offset = index + 1
            guard eligible(row) else { continue }
            state.seen[key] = now
            guard !state.finished.contains(key) else { continue }
            var progress = state.progress[key] ?? .init()
            do {
                switch try await lookup(row.request, &progress) {
                case .more:
                    // A completed multi-visit scan cannot establish absence.
                    // Respect the normal cooldown before starting it again.
                    let completed = state.progress[key] != nil && progress.series == nil && progress.searchOffset == 0
                    state.progress[key] = completed ? nil : progress
                    if !completed { retry = true }
                case .observed(var hit):
                    state.progress[key] = nil
                    hit?.requestedTMDbID = row.request.tmdbId
                    hit?.requestKey = key
                    hit?.title = row.request.title
                    hit?.requesterID = row.request.requestedByProfileId
                    if state.observe(key, playable: hit != nil), let hit, !hits.contains(hit) {
                        hits.append(hit)
                    }
                }
            } catch {
                retry = true
            }
            budget -= 1
            if budget == 0 { break }
        }
        if state.offset >= list.requests.count {
            state.offset = 0
            state.anchor = nil
            state.cursor = list.nextCursor == state.cursor ? nil : list.nextCursor
        } else {
            state.anchor = keys[state.offset]
        }
        guard !Task.isCancelled, let data = try? JSONEncoder().encode(state) else { return nil }
        return (data, hits, retry || state.cursor != nil || state.anchor != nil)
    }

    nonisolated static func eligible(_ row: MyMediaRequest) -> Bool {
        let request = row.request
        // Vivid can request standard copies only. A title match cannot
        // establish that an external Seerr 4K upgrade is playable.
        return row.isOwn && row.hasTitle && !row.requires4K && request.outcome == .active && request.tmdbId > 0
            && !request.id.isEmpty && !request.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && [.movie, .series].contains(request.mediaType)
            && [.pending, .approved, .queued, .downloading, .completed].contains(request.status)
    }

    /// A 4K request can be declined like any other, and one with no title
    /// gets an alert that doesn't name it.
    nonisolated static func watchesForDecline(_ row: MyMediaRequest) -> Bool {
        row.isOwn && !row.request.id.isEmpty && [.movie, .series].contains(row.request.mediaType)
            && [.active, .declined].contains(row.request.outcome)
    }

    enum Resolution {
        case more
        case observed(AvailabilityHit?)
    }

    @MainActor
    struct Library {
        var search: @MainActor (MediaRequest, Int) async throws -> (ids: [String], more: Bool)
        var matches: @MainActor (String, MediaRequest) async throws -> Bool
        var seasons: @MainActor (String) async throws -> [Int]
        var episodes: @MainActor (String, Int) async throws -> [AvailabilityHit]
        var check: @MainActor (AvailabilityHit) async throws -> Bool

        static func live(_ auth: CapturedOrdinaryRequestAuth) -> Self {
            Self(search: { request, offset in
                try await RequestLibraryLookup.search(title: request.title, type: request.mediaType, offset: offset, auth: auth)
            }, matches: { id, request in
                let detail = try await VividAPI.shared.itemDetail(contentId: id, expectedAuth: auth)
                return RequestLibraryLookup.matches(detail, id: id, type: request.mediaType, tmdbId: request.tmdbId)
            }, seasons: { id in
                try await VividAPI.shared.seasons(seriesId: id, expectedAuth: auth).seasons.map(\.seasonNumber)
            }, episodes: { id, number in
                try await VividAPI.shared.episodes(seriesId: id, seasonNumber: number, expectedAuth: auth).episodes
                    .filter { $0.seasonNumber == number && $0.episodeNumber > 0 && (MediaServerProvider.forServerID(auth.account.serverId).usesNativeUser || $0.files?.isEmpty != true) }
                    .map { AvailabilityHit(contentID: $0.contentId, seriesID: id, season: number, episode: $0.episodeNumber) }
            }, check: { try await EpisodeAvailability.check($0, auth: auth) })
        }
    }

    /// A partial search cannot establish absence. Save its position for the
    /// next visit, including the position within a long placeholder season.
    static func resolve(
        _ request: MediaRequest, progress: inout RequestAlertSnapshot.Lookup, library: Library, passes: Int = 1
    ) async throws -> Resolution {
        let resumed = progress.searchOffset > 0 || progress.series != nil || progress.examined != nil
        var uncertain = resumed
        var budget = 4 * passes
        var seasonsLeft = 2 * passes
        var checked = progress.examined ?? []
        func probe(_ id: String, cursor: inout RequestAlertSnapshot.Lookup) async throws -> Resolution {
            guard RequestLibraryLookup.safeID(id), checked.insert(id).inserted else { return .observed(nil) }
            try Task.checkCancellation()
            do {
                guard try await library.matches(id, request) else { return .observed(nil) }
            } catch HTTPError.http(404, _) {
                // A supplied Silo ID can be hidden from this profile.
                return .observed(nil)
            }
            do {
                if request.mediaType == .movie {
                    let hit = AvailabilityHit(contentID: id, seriesID: nil, season: nil, episode: nil)
                    return .observed(try await library.check(hit) ? hit : nil)
                }
                let result = try await inspectSeries(id, request: request, progress: &cursor, library: library,
                                                     budget: &budget, seasonsLeft: &seasonsLeft, uncertain: &uncertain)
                if case .more = result {
                    checked.remove(id)
                    cursor.examined = checked
                }
                return result
            } catch HTTPError.http(404, _) {
                // The identity matched but the file or season read failed.
                uncertain = true
                return .observed(nil)
            }
        }
        if let preferred = progress.series ?? request.libraryContentId {
            let result = try await probe(preferred, cursor: &progress)
            guard case .observed(nil) = result else { return result }
        }
        for pageNumber in 1...passes {
            try Task.checkCancellation()
            let offset = max(0, progress.searchOffset - 1)
            let page = try await library.search(request, offset)
            if progress.searchOffset > 0 && (progress.boundary == nil || page.ids.first != progress.boundary
                                             || (page.more && page.ids.count <= 1)) {
                progress = .init()
                return .more
            }
            for id in page.ids {
                let result = try await probe(id, cursor: &progress)
                if case .observed(nil) = result { continue }
                return result
            }
            guard page.more else { break }
            progress = .init(searchOffset: offset + page.ids.count, boundary: page.ids.last)
            if pageNumber == passes { return .more }
        }
        progress = .init()
        return uncertain ? .more : .observed(nil)
    }

    private static func inspectSeries(
        _ id: String, request: MediaRequest, progress: inout RequestAlertSnapshot.Lookup, library: Library,
        budget: inout Int, seasonsLeft: inout Int, uncertain: inout Bool
    ) async throws -> Resolution {
        let selected = Set(request.seasons ?? [])
        try Task.checkCancellation()
        let numbers = try await library.seasons(id).filter {
            $0 > 0 && (selected.isEmpty || selected.contains($0))
        }.sorted()
        // A position is meaningful only in the list that supplied it.
        if progress.series != id || progress.seasonList != numbers {
            progress = .init(searchOffset: progress.searchOffset, boundary: progress.boundary,
                             series: id, seasonList: numbers)
        }
        for index in numbers.indices.dropFirst(progress.seasonIndex).prefix(seasonsLeft) {
            seasonsLeft -= 1
            try Task.checkCancellation()
            let episodes = try await library.episodes(id, numbers[index])
            if progress.episodeList != episodes {
                progress.episodeIndex = 0
                progress.episodeList = episodes
            }
            for hit in episodes.dropFirst(progress.episodeIndex) {
                try Task.checkCancellation()
                guard budget > 0 else { return .more }
                guard RequestLibraryLookup.safeID(hit.contentID) else { throw HTTPError.invalidResponse }
                do {
                    if try await library.check(hit) { return .observed(hit) }
                } catch HTTPError.http(404, _) {
                    uncertain = true
                }
                progress.episodeIndex += 1
                budget -= 1
            }
            progress.episodeIndex = 0
            progress.episodeList = nil
            progress.seasonIndex = index + 1
        }
        guard progress.seasonIndex == numbers.count else { return .more }
        progress = .init(searchOffset: progress.searchOffset, boundary: progress.boundary)
        return .observed(nil)
    }
}
#endif
