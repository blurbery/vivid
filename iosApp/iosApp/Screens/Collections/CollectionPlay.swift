import Foundation
import Observation

/// Play on a collection or playlist: it starts the first title the profile
/// hasn't watched, or the next episode of a series, and puts the titles after
/// it in the playback queue in order. With everything watched it starts from
/// the first.
@MainActor
@Observable
final class CollectionPlay {
    /// The most titles read, and the most put in the queue.
    nonisolated static let titleLimit = 5_000
    nonisolated static let queueLimit = 100
    /// Each series costs a request for its seasons, one or two for its
    /// episodes and, once started, one for when they were watched. So the
    /// queue stops before one more than this rather than skip it.
    nonisolated static let seriesLimit = 20

    /// A film or episode ready to play.
    struct Playable: Equatable, Sendable {
        let contentId: String
        let title: String
        var seriesId: String? = nil
        var seriesTitle: String? = nil
        var seasonNumber: Int? = nil
        var episodeNumber: Int? = nil
        var hidesTitle = false

        var queueEntry: PlaybackQueueEntry {
            PlaybackQueueEntry(
                contentId: contentId, title: title, seriesId: seriesId, seriesTitle: seriesTitle,
                seasonNumber: seasonNumber, episodeNumber: episodeNumber, hidesTitle: hidesTitle
            )
        }
    }

    enum Failure: Identifiable {
        case unreachable, loadFailed, nothingToPlay
        var id: Self { self }

        var title: String {
            self == .unreachable ? String(localized: "Can't Reach Server") : String(localized: "Unable to Play")
        }

        var message: String? {
            switch self {
            case .unreachable: String(localized: "Can't reach the server. Check your connection and try again.")
            case .loadFailed: String(localized: "Something went wrong while talking to the server.")
            case .nothingToPlay: nil
            }
        }
    }

    typealias Resolve = @Sendable (BrowseItem) async throws -> Playable?

    /// From the press until the player opens.
    private(set) var isPreparing = false
    var failure: Failure?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// What the last Play put in the queue, so another Play, or a title the
    /// viewer starts on its own, takes out what's left of it. Titles the
    /// viewer queued stay.
    @ObservationIgnored private static var queued: [UUID] = []
    @ObservationIgnored private static weak var filledQueue: PlaybackQueue?

    func press(router: AppRouter, titles: @escaping @MainActor () async throws -> [BrowseItem]) {
        guard !isPreparing else { return }
        isPreparing = true
        let start = VividPlaybackHold.shared.waitingStart()
        let path = router.path
        let scope = VividCacheScope.current
        // Read here, since the settings belong to the main actor.
        let hidesTitles = PlayerSettings.shared.hidesEpisodeTitles
            && PlayerSettings.shared.episodeSpoilerScope == .allUnwatched
        let resolve: Resolve = { item in
            // Another account's server is never asked about these titles.
            guard scope == VividCacheScope.current else { throw CancellationError() }
            return try await Self.playable(item, scope: scope, hidesUnwatchedTitles: hidesTitles)
        }
        let resolveQueued: Resolve = { item in
            guard scope == VividCacheScope.current else { throw CancellationError() }
            return try await Self.playable(item, scope: scope, hidesUnwatchedTitles: hidesTitles, forQueue: true)
        }
        task = Task { [weak self] in
            do {
                let ordered = Self.supported(try await titles())
                let first = try await Self.first(in: ordered, resolve: resolve)
                let following = first.map { Self.following(in: ordered, after: $0.index) } ?? []
                // Titles up to the next series need no request, so they're
                // queued before the first one starts, and its Next Up is right
                // from the beginning. So is a series that comes straight after
                // it, or a title the viewer queued could play in between. Read
                // before the checks below, so nothing can change between those
                // and the player opening.
                let films = following.prefix { !VividMediaType.isSeries($0.type) }.count
                let ready = following.prefix(max(films, 1))
                let playableNow = await Self.resolved(Array(ready), resolve: resolveQueued)
                guard let self, !Task.isCancelled else { return }
                isPreparing = false
                guard router.path == path, router.presentedPlayer == nil, scope == VividCacheScope.current,
                      VividPlaybackHold.shared.permitsPlay(.viewer(start)) else { return }
                guard let first else {
                    failure = .nothingToPlay
                    return
                }
                let usesQueue = PlaybackQueue.shared.canPresent
                if usesQueue { Self.enqueue(playableNow, in: .shared) }
                router.presentPlayer(
                    contentId: first.title.contentId, posterURL: ordered[first.index].posterUrl,
                    backdropURL: ordered[first.index].backdropUrl, viewerStart: start, keepsCollectionQueue: true
                )
                guard usesQueue, ready.count < following.count, let player = router.presentedPlayer?.id else { return }
                let rest = Array(following.dropFirst(ready.count))
                let reading = Task { await Self.resolved(rest, resolve: resolveQueued) }
                let switched = NotificationCenter.default.addObserver(
                    forName: TokenStore.profileIdentityChanged, object: nil, queue: nil
                ) { _ in reading.cancel() }
                Task {
                    await Self.closed(player, in: router)
                    reading.cancel()
                }
                let found = await reading.value
                NotificationCenter.default.removeObserver(switched)
                guard router.presentedPlayer?.id == player, scope == VividCacheScope.current else { return }
                Self.extend(found, in: .shared)
            } catch {
                guard let self, !Task.isCancelled else { return }
                isPreparing = false
                // Another account has nothing to be told about this one.
                guard scope == VividCacheScope.current else { return }
                failure = Self.failure(for: error)
            }
        }
    }

    /// Returns when that player closes or another takes its place.
    static func closed(_ player: UUID, in router: AppRouter) async {
        while router.presentedPlayer?.id == player {
            await withCheckedContinuation { changed in
                withObservationTracking {
                    _ = router.presentedPlayer?.id
                } onChange: {
                    changed.resume()
                }
            }
        }
    }

    /// Leaving the page before the player opens gives up the Play. Once it's
    /// open the rest still joins the queue.
    func cancel() {
        guard isPreparing else { return }
        task?.cancel()
        isPreparing = false
    }

    // MARK: Order

    /// The films, episodes and series, in order.
    nonisolated static func supported(_ titles: [BrowseItem]) -> [BrowseItem] {
        titles.filter { VividMediaType.isSeries($0.type) || VividMediaType.isDirectlyPlayable($0.type) }
    }

    /// The first title that can play, and its place, watched ones only when
    /// no other can. A series with nothing to play is passed over; a request
    /// that fails isn't, so the wrong title never starts.
    nonisolated static func first(
        in titles: [BrowseItem], resolve: Resolve
    ) async throws -> (title: Playable, index: Int)? {
        for watched in [false, true] {
            for (index, item) in titles.enumerated() where (item.userState?.played == true) == watched {
                try Task.checkCancellation()
                if let title = try await resolve(item) { return (title, index) }
            }
        }
        return nil
    }

    /// The titles after `index` that go in the queue.
    nonisolated static func following(in titles: [BrowseItem], after index: Int) -> [BrowseItem] {
        var following: [BrowseItem] = []
        var series = 0
        for item in titles.dropFirst(index + 1).prefix(queueLimit) {
            if VividMediaType.isSeries(item.type) { series += 1 }
            if series > seriesLimit { break }
            following.append(item)
        }
        return following
    }

    /// `items` ready to play, in order. One that can't play is left out.
    nonisolated static func resolved(_ items: [BrowseItem], resolve: @escaping Resolve) async -> [Playable] {
        await withTaskGroup(of: (Int, Playable?).self) { group in
            var found = [Playable?](repeating: nil, count: items.count)
            var next = 0
            func start() {
                guard next < items.count else { return }
                let position = next
                next += 1
                group.addTask { (position, try? await resolve(items[position])) }
            }
            for _ in 0..<4 { start() }
            for await (position, title) in group {
                found[position] = title
                start()
            }
            return found.compactMap { $0 }
        }
    }

    /// Puts `titles` ahead of anything the viewer queued, in place of what's
    /// left of the last collection.
    static func enqueue(_ titles: [Playable], in queue: PlaybackQueue) {
        removeLeftovers(from: queue)
        extend(titles, in: queue)
    }

    /// Adds `titles` after this collection's others and ahead of anything the
    /// viewer queued, in one move, so the player's Next Up changes once.
    static func extend(_ titles: [Playable], in queue: PlaybackQueue) {
        let before = queue.entries
        let place = before.lastIndex { queued.contains($0.id) }.map { $0 + 1 } ?? 0
        let entries = titles.map(\.queueEntry)
        for entry in entries { queue.add(entry, next: false) }
        queued += entries.map(\.id)
        filledQueue = queue
        guard place < before.count, queue.entries.count > before.count else { return }
        queue.move(fromOffsets: IndexSet(before.count..<queue.entries.count), toOffset: place)
    }

    /// Takes out what's left of the last collection, last first, so what
    /// plays next changes no more than it must.
    static func removeLeftovers(from queue: PlaybackQueue) {
        for id in queued.reversed() { queue.remove(id) }
        queued = []
    }

    /// The viewer started a title outside the collection.
    static func leaveCollection() {
        guard let filledQueue else { return }
        removeLeftovers(from: filledQueue)
        Self.filledQueue = nil
    }

    // MARK: Titles

    /// `hidesUnwatchedTitles` is Hide Episode Titles Too with All Unwatched,
    /// as on Home. The pages these titles come from don't say how far through
    /// a series the viewer is, so Later Episodes can't be judged here.
    /// `forQueue` leaves out an episode that hasn't aired, as the queue does
    /// elsewhere, though Play starts one whose file is already there.
    nonisolated private static func playable(
        _ item: BrowseItem, scope: String?, hidesUnwatchedTitles: Bool, forQueue: Bool = false
    ) async throws -> Playable? {
        guard VividMediaType.isSeries(item.type) else {
            if item.isEpisode, !mayPlay(airDate: item.releaseDate, forQueue: forQueue) { return nil }
            let hides = item.isEpisode && item.userState?.played != true && hidesUnwatchedTitles
            return Playable(
                contentId: item.contentId, title: title(item.title, episode: item.episodeNumber, hides: hides),
                seriesId: item.episodeContext?.seriesId, seriesTitle: item.seriesTitle, seasonNumber: item.seasonNumber, episodeNumber: item.episodeNumber,
                hidesTitle: hides
            )
        }
        guard let episode = try await nextEpisode(ofSeries: item.contentId, scope: scope, forQueue: forQueue) else { return nil }
        let hides = episode.userData?.played != true && hidesUnwatchedTitles
        return Playable(
            contentId: episode.contentId, title: title(episode.title, episode: episode.episodeNumber, hides: hides),
            seriesId: item.contentId, seriesTitle: item.title,
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber, hidesTitle: hides
        )
    }

    /// The episode the series page's Play would start.
    nonisolated private static func nextEpisode(ofSeries id: String, scope: String?, forQueue: Bool) async throws -> EpisodeListItem? {
        let seasons = try await MetadataRequestPool.shared.seasons(seriesId: id).seasons.sortedForDisplay()
        let lists = await SeasonLists { try await MetadataRequestPool.shared.episodes(seriesId: id, seasonNumber: $0).episodes }
        if let next = await carryOn(ofSeries: id, scope: scope, seasons: seasons, lists: lists) {
            return mayPlay(airDate: next.airDate, forQueue: forQueue) ? next : nil
        }
        try Task.checkCancellation()
        guard let opening = ItemDetailViewModel.openingSeason(of: seasons) else { return nil }
        var finished: EpisodeListItem?
        // Emby can leave out a season's counts, so one that turns out to be
        // finished is followed by the next, except those known to be.
        for season in seasons.drop(while: { $0.seasonNumber != opening.seasonNumber })
        where season.seasonNumber == opening.seasonNumber || season.userData?.played != true {
            try Task.checkCancellation()
            var page = await lists.pages[season.seasonNumber]
            if page == nil {
                page = try await MetadataRequestPool.shared.episodes(seriesId: id, seasonNumber: season.seasonNumber).episodes
            }
            guard let episode = EpisodeShuffleQueue.defaultEpisode(ItemDetailViewModel.sortedEpisodes(page ?? [])) else {
                continue
            }
            // Caught up, with the next one here early: nothing to queue yet.
            if !mayPlay(airDate: episode.airDate, forQueue: forQueue) { return nil }
            // One being watched again counts, as it does on the series' page.
            if episode.userData?.played != true || episode.userData?.isInProgress == true { return episode }
            if finished == nil { finished = episode }
        }
        return finished
    }

    /// Where the page's Play carries on by the server's dates, as in a
    /// rewatch. Nil leaves the choice to the seasons. One that failed is read
    /// again there, so that is still reported.
    private static func carryOn(ofSeries id: String, scope: String?, seasons: [Season], lists: SeasonLists) async -> EpisodeListItem? {
        guard scope == VividCacheScope.current else { return nil }
        let found = await SeriesCarryOn.find(
            { await SeriesWatchDates.recent(seriesId: id) }, seasons: seasons,
            unavailable: SeriesCarryOn.siloUnavailable(in: scope), page: { await lists.page($0) }
        )
        guard let found else { return nil }
        return lists.pages[found.season]?.first { $0.contentId == found.episodeId }
    }

    nonisolated static func mayPlay(airDate: String?, forQueue: Bool, now: Date = Date()) -> Bool {
        !forQueue || EpisodeShuffleQueue.canQueueDetail(type: "episode", airDate: airDate, hasFiles: nil, now: now)
    }

    nonisolated private static func title(_ title: String?, episode: Int?, hides: Bool) -> String {
        if !hides, let own = EpisodeCardCaption.ownTitle(title) { return own }
        return episode.map { String(localized: "Episode \(String($0))") } ?? ""
    }

    nonisolated static func failure(for error: Error) -> Failure {
        if case HTTPError.network = error { return .unreachable }
        return error is URLError ? .unreachable : .loadFailed
    }
}
