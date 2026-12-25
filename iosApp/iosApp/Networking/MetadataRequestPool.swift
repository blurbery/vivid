import Foundation
import Synchronization

/// Lets callers asking for the same thing at the same moment share one
/// request.
///
/// Nothing is kept once a request finishes, so this is not a cache: the next
/// caller starts a new request, a failure can be retried at once, and code
/// that must see the server's latest answer (writes, polling) goes straight
/// to `VividAPI` instead.
actor MetadataSingleFlight<Key: Hashable & Sendable, Value: Sendable> {
    /// One running request and the callers waiting on it. Each caller holds
    /// a ticket, so a cancellation only ever withdraws the caller it belongs
    /// to, even if a newer request has since started under the same key.
    private struct Shared {
        let work: Task<Value, Error>
        var tickets: Set<UUID> = []
    }

    private var inFlight: [Key: Shared] = [:]

    /// `operation` keeps the isolation of the code that wrote it (as a
    /// `Task` closure does), so a main-actor caller's closure still runs on
    /// the main actor.
    func value(
        for key: Key,
        @_inheritActorContext operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let ticket = UUID()
        let work = join(key, ticket: ticket, startingWith: operation)
        let outcome = await withTaskCancellationHandler {
            await work.result
        } onCancel: {
            Task { await self.leave(key, ticket: ticket, stoppingWorkIfLast: true) }
        }
        leave(key, ticket: ticket, stoppingWorkIfLast: false)
        try Task.checkCancellation()
        return try outcome.get()
    }

    private func join(
        _ key: Key,
        ticket: UUID,
        startingWith operation: @escaping @Sendable () async throws -> Value
    ) -> Task<Value, Error> {
        var shared = inFlight[key] ?? Shared(work: Task { try await operation() })
        shared.tickets.insert(ticket)
        inFlight[key] = shared
        return shared.work
    }

    /// Withdraws one caller. A request keeps running while anyone still
    /// waits for it; when a cancelled caller was the last one, it's stopped.
    private func leave(_ key: Key, ticket: UUID, stoppingWorkIfLast: Bool) {
        guard var shared = inFlight[key], shared.tickets.remove(ticket) != nil else { return }
        guard shared.tickets.isEmpty else {
            inFlight[key] = shared
            return
        }
        inFlight[key] = nil
        if stoppingWorkIfLast {
            shared.work.cancel()
        }
    }
}

/// Shared requests for the everyday metadata reads that opt in.
///
/// Every key carries the signed-in account (its credential generation, never
/// the credential) and the profile, so nothing asked for after a server or
/// profile switch joins a request made for the previous one. An item detail
/// whose freshness depends on something outside it passes that revision as
/// `freshnessDiscriminator`. Pollers waiting on a write call `VividAPI`
/// directly.
final class MetadataRequestPool: Sendable {
    static let shared = MetadataRequestPool()

    /// A request target tied to the identity it was asked for.
    private struct Scoped<Target: Hashable & Sendable>: Hashable, Sendable {
        let identity: RefreshAccountIdentity?
        let profile: String?
        let writes: Int
        let target: Target
    }

    private struct DetailTarget: Hashable, Sendable {
        let contentID: String
        let revision: String?
        let hasPageDetails: Bool
    }

    private struct SeasonTarget: Hashable, Sendable {
        let seriesID: String
        let season: Int
    }

    /// The sign-in a request is scoped to and the reads the pool shares.
    /// The app uses `live`; tests supply their own, so they need no server.
    struct Source: Sendable {
        var signIn: @Sendable () async -> CapturedOrdinaryRequestAuth?
        var itemDetail: @Sendable (_ contentId: String, _ extras: Bool) async throws -> ItemDetail
        var seasons: @Sendable (_ seriesId: String) async throws -> SeasonsResponse
        var episodes: @Sendable (_ seriesId: String, _ seasonNumber: Int) async throws -> EpisodesResponse
        var watchDetail: @Sendable (_ contentId: String) async throws -> WatchDetail
        /// `itemDetail` with `ItemDetail.pageDetails`.
        var pageDetail: @Sendable (_ contentId: String, _ extras: Bool) async throws -> ItemDetail = {
            try await VividAPI.shared.itemDetail(contentId: $0, extras: $1, pageDetails: true)
        }

        static let live = Source(
            signIn: { await TokenStore.shared.captureOrdinaryRequestAuth() },
            itemDetail: { try await VividAPI.shared.itemDetail(contentId: $0, extras: $1) },
            seasons: { try await VividAPI.shared.seasons(seriesId: $0) },
            episodes: { try await VividAPI.shared.episodes(seriesId: $0, seasonNumber: $1) },
            watchDetail: { try await VividAPI.shared.watchDetail(contentId: $0) }
        )
    }

    private let source: Source
    /// Moves on as a favourite or watched change on Emby or Jellyfin is sent
    /// and again once it's answered.
    private let writes = Mutex(0)
    private let details = MetadataSingleFlight<Scoped<DetailTarget>, ItemDetail>()
    private let seasonLists = MetadataSingleFlight<Scoped<String>, SeasonsResponse>()
    private let episodeLists = MetadataSingleFlight<Scoped<SeasonTarget>, EpisodesResponse>()
    private let watchDetails = MetadataSingleFlight<Scoped<String>, WatchDetail>()

    init(source: Source = .live) {
        self.source = source
    }

    /// Called before and after a favourite or watched change on Emby or
    /// Jellyfin, so whoever asks next never joins a request sent before it.
    func noteUserDataWrite() {
        writes.withLock { $0 += 1 }
    }

    var userDataWrites: Int { writes.withLock { $0 } }

    func itemDetail(contentId: String, freshnessDiscriminator: String? = nil, extras: Bool = false,
                    pageDetails: Bool = false) async throws -> ItemDetail {
        // A read with extras or page details never shares a flight with one
        // without them.
        let revision = extras ? (freshnessDiscriminator ?? "") + "|extras" : freshnessDiscriminator
        let key = await scoped(DetailTarget(contentID: contentId, revision: revision, hasPageDetails: pageDetails))
        let read = pageDetails ? source.pageDetail : source.itemDetail
        return try await details.value(for: key) { try await read(contentId, extras) }
    }

    func seasons(seriesId: String) async throws -> SeasonsResponse {
        let key = await scoped(seriesId)
        return try await seasonLists.value(for: key) { [source] in try await source.seasons(seriesId) }
    }

    func episodes(seriesId: String, seasonNumber: Int) async throws -> EpisodesResponse {
        let key = await scoped(SeasonTarget(seriesID: seriesId, season: seasonNumber))
        return try await episodeLists.value(for: key) { [source] in
            try await source.episodes(seriesId, seasonNumber)
        }
    }

    func watchDetail(contentId: String) async throws -> WatchDetail {
        let key = await scoped(contentId)
        return try await watchDetails.value(for: key) { [source] in try await source.watchDetail(contentId) }
    }

    private func scoped<Target: Hashable & Sendable>(_ target: Target) async -> Scoped<Target> {
        let signIn = await source.signIn()
        return Scoped(identity: signIn?.account, profile: signIn?.profileId, writes: userDataWrites, target: target)
    }
}
