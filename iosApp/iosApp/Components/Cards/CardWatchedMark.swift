import Combine
import Foundation

/// The last watched mark the server took for the profile in use, wherever it
/// was made, so every card showing that title agrees straight away.
@Observable @MainActor
final class CardWatchedMarks {
    static let shared = CardWatchedMarks()

    struct Mark: Equatable {
        let id = UUID()
        let contentId: String
        let played: Bool
        let madeAt = Date()

        /// What a card for this title shows over the server's last answer:
        /// nothing once that already says the same.
        func shown(over serverValue: Bool?) -> Bool? {
            played == (serverValue ?? false) ? nil : played
        }
    }

    private(set) var latest: Mark?
    /// Each mark as it's made. `latest` alone can miss one of two that land
    /// before SwiftUI updates, which a list counting them can't afford.
    @ObservationIgnored let made = PassthroughSubject<Mark, Never>()
    /// This session's marks, for a list read before one of them. Emptied
    /// when someone else starts watching.
    @ObservationIgnored private var marks: [String: Mark] = [:]
    @ObservationIgnored private var scope: String?
    /// Everyone's newest marks, so a save that ends after a profile switch
    /// still knows whether its title was marked again. Never emptied: a save
    /// on its way would lose what it needs, and an entry is only a few words.
    @ObservationIgnored private var newest: [Owned: Bool] = [:]
    private static let limit = 500

    private struct Owned: Hashable {
        let server: String
        let profile: String
        let contentId: String
    }
    @ObservationIgnored private var observer: (any NSObjectProtocol)?
    @ObservationIgnored private let viewer: @MainActor () -> (server: String, profile: String)?

    init(
        center: NotificationCenter = .default,
        viewer: @escaping @MainActor () -> (server: String, profile: String)? = {
            guard let server = ServerRegistry.activeServerIDSnapshot, let profile = AuthService.shared.profileId else { return nil }
            return (server, profile)
        },
        isCurrent: @escaping @MainActor @Sendable (_ serverId: String, _ profileId: String) -> Bool = {
            ServerRegistry.activeServerIDSnapshot == $0 && AuthService.shared.profileId == $1
        }
    ) {
        self.viewer = viewer
        observer = center.addObserver(forName: .watchedMarkDidChange, object: nil, queue: .main) { [weak self] notification in
            // A mark that can't say whose it is could be another profile's.
            guard let change = notification.object as? WatchedMarkChange,
                  let server = change.serverId, let profile = change.profileId else { return }
            MainActor.assumeIsolated {
                self?.newest[Owned(server: server, profile: profile, contentId: change.contentId)] = change.played
                guard isCurrent(server, profile) else { return }
                self?.note(Mark(contentId: change.contentId, played: change.played))
            }
        }
    }

    private func note(_ mark: Mark) {
        let current = VividCacheScope.current
        if scope != current || marks.count >= Self.limit { marks = [:] }
        scope = current
        marks[mark.contentId] = mark
        latest = mark
        made.send(mark)
    }

    /// How the title was marked after `date`, or nil when it wasn't.
    func played(_ contentId: String, since date: Date) -> Bool? {
        guard scope == VividCacheScope.current, let mark = marks[contentId], mark.madeAt > date else { return nil }
        return mark.played
    }

    /// Whether nothing newer says otherwise about a mark the server took.
    func isLatest(_ contentId: String, played: Bool) -> Bool {
        self.played(contentId, since: .distantPast) != !played
    }

    /// The same for a mark of that profile's, in use or not.
    func isLatest(_ contentId: String, played: Bool, server: String, profile: String) -> Bool {
        newest[Owned(server: server, profile: profile, contentId: contentId)] != !played
    }

    /// A title's state in a list, with what has changed in Vivid since the
    /// list was read, so a card made again shows what the last one did.
    func state(of item: BrowseItem) -> MediaItemUserState? {
        state(of: item, readAt: item.readAt.date)
    }

    func state(of item: BrowseItem, readAt date: Date?) -> MediaItemUserState? {
        guard let state = item.userState else { return nil }
        let date = date ?? .distantPast
        let kept = ResponseCache.shared.get(CacheKey.itemUserState(item.contentId), as: UserItemState.self)
        let lists = kept.flatMap { $0.readAt > date ? $0 : nil }
        return MediaItemUserState(
            played: played(item.contentId, since: date) ?? state.played,
            isFavorite: lists?.isFavorite ?? state.isFavorite,
            inWatchlist: lists?.inWatchlist ?? state.inWatchlist
        )
    }

    // MARK: Silo's Watchlist

    /// What the viewer last did here with a title on the Watchlist. Taking
    /// one off is never Silo's doing, nor Undo's to change.
    @ObservationIgnored private var listedByHand: [[String]: (isListed: Bool, at: Date)] = [:]

    func noteWatchlistChange(_ contentId: String, isListed: Bool, server: String, profile: String) {
        listedByHand[[server, profile, contentId]] = (isListed, Date())
    }

    /// The viewer's changes on their way to the server, and films Undo is
    /// putting back. The viewer's has to arrive last, as it's the newer.
    @ObservationIgnored private var changing: [[String]: Int] = [:]
    @ObservationIgnored private var returning: [[String]: Task<Bool, Never>] = [:]

    /// Call before sending the viewer's own change. Waits for a film Undo is
    /// putting back just now, and says whether it had to.
    func beginWatchlistChange(_ contentId: String, server: String, profile: String) async -> Bool {
        let key = [server, profile, contentId]
        changing[key, default: 0] += 1
        guard let returning = returning[key] else { return false }
        _ = await returning.value
        return true
    }

    /// `isListed` is nil when the server didn't take the change.
    func endWatchlistChange(_ contentId: String, isListed: Bool?, server: String, profile: String) {
        let key = [server, profile, contentId]
        if let isListed { noteWatchlistChange(contentId, isListed: isListed, server: server, profile: profile) }
        let left = (changing[key] ?? 1) - 1
        changing[key] = left > 0 ? left : nil
    }

    /// Undo's own addition.
    func putBack(_ contentId: String, server: String, profile: String, _ add: @escaping @MainActor () async -> Bool) async -> Bool {
        let key = [server, profile, contentId]
        let adding = Task { @MainActor in await add() }
        returning[key] = adding
        defer { returning[key] = nil }
        return await adding.value
    }

    private func byHand(_ contentId: String) -> (isListed: Bool, at: Date)? {
        guard let viewer = viewer() else { return nil }
        return listedByHand[[viewer.server, viewer.profile, contentId]]
    }

    /// Or it's being changed right now, which settles where it belongs.
    func isTakenOffByHand(_ contentId: String, since date: Date) -> Bool {
        if let viewer = viewer(), changing[[viewer.server, viewer.profile, contentId]] != nil { return true }
        return byHand(contentId).map { !$0.isListed && $0.at >= date } ?? false
    }

    /// Titles that a list asked for at `date` says are on the Watchlist. One
    /// taken off here before that has been put back somewhere else.
    func noteListed(_ contentIds: some Sequence<String>, askedAt date: Date) {
        guard !listedByHand.isEmpty, let viewer = viewer() else { return }
        for id in contentIds where isTakenOffByHand(id, since: .distantPast) && !isTakenOffByHand(id, since: date) {
            listedByHand[[viewer.server, viewer.profile, id]] = nil
        }
    }

    /// Whether a card's film is on the Watchlist, when its row can be from
    /// before the viewer changed that. Added long ago says nothing: it could
    /// have been taken off on another device since.
    func isListed(_ contentId: String, inRow: Bool) -> Bool {
        guard let last = byHand(contentId) else { return inRow }
        return last.isListed ? inRow || last.at.timeIntervalSinceNow > -5 * 60 : false
    }

    struct WatchlistExit: Equatable {
        let id = UUID()
        let contentId: String
        /// Undo put the film back.
        var isBack = false
    }

    /// The last film Silo took off the Watchlist because it was watched, or
    /// that came back with Undo, for the cards showing it.
    private(set) var leftWatchlist: WatchlistExit?

    /// Silo takes a watched film off the Watchlist a moment after it takes
    /// the mark, unless the profile has that turned off, so it's asked. True
    /// when the film has gone.
    @discardableResult
    func checkWatchlist(
        contentId: String, isFavorite: Bool,
        isListed: @Sendable (String) async throws -> Bool = { try await VividAPI.shared.isInWatchlist(contentId: $0) },
        isTakenOff: (@MainActor (String) -> Bool)? = nil,
        pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> Bool {
        let current = VividCacheScope.current
        let began = Date()
        let isTakenOff = isTakenOff ?? { self.isTakenOffByHand($0, since: began) }
        for wait in [Duration.milliseconds(400), .seconds(2)] {
            guard (try? await pause(wait)) != nil, current == VividCacheScope.current,
                  isLatest(contentId, played: true) else { return false }
            guard let listed = try? await isListed(contentId), !listed else { continue }
            // Undone meanwhile, and that sees to the Watchlist itself.
            guard current == VividCacheScope.current, isLatest(contentId, played: true) else { return false }
            guard !isTakenOff(contentId) else { return false }
            PersonalListSync.noteWatchlist(contentId: contentId, isFavorite: isFavorite, isListed: false)
            leftWatchlist = WatchlistExit(contentId: contentId)
            return true
        }
        return false
    }

    /// Undo for the above. Silo can still be taking the film off when the mark
    /// is taken back, or a request can fail, so it's looked at again. One the
    /// viewer took off themselves since the mark stays off. False when the
    /// film should be back and couldn't be.
    @discardableResult
    func returnToWatchlist(
        contentId: String, isFavorite: Bool, scope current: String?, markedAt: Date = .distantPast,
        waits: [Duration] = [.zero, .milliseconds(2_500), .seconds(10)],
        isListed: @Sendable (String) async throws -> Bool,
        add: @MainActor (_ contentId: String, _ isFavorite: Bool) async -> Bool,
        isTakenOff: (@MainActor (String) -> Bool)? = nil,
        pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> Bool {
        let isTakenOff = isTakenOff ?? { self.isTakenOffByHand($0, since: markedAt) }
        var isBack = false, hasTried = false
        for wait in waits {
            guard (try? await pause(wait)) != nil, current == VividCacheScope.current,
                  isLatest(contentId, played: false) else { return true }
            guard let listed = try? await isListed(contentId) else { continue }
            guard current == VividCacheScope.current, isLatest(contentId, played: false) else { return true }
            // It took an addition whose answer was lost, so the cards still
            // have to hear.
            let isNews = listed && hasTried && !isBack
            isBack = listed
            guard !listed || isNews else { continue }
            guard !isTakenOff(contentId) else { return true }
            if isNews {
                PersonalListSync.noteWatchlist(contentId: contentId, isFavorite: isFavorite, isListed: true)
            } else {
                hasTried = true
                isBack = await add(contentId, isFavorite)
            }
            // Marked again or taken off meanwhile, which has the last word.
            guard current == VividCacheScope.current, isLatest(contentId, played: false), !isTakenOff(contentId) else { return true }
            if isBack { leftWatchlist = WatchlistExit(contentId: contentId, isBack: true) }
        }
        return isBack
    }
}

/// What a poster shows of its watched mark while presses are being saved.
struct CardWatchedState: Equatable {
    /// Over the server's own answer.
    private(set) var shown: Bool?
    private var saved: Bool?
    private var pending = 0

    mutating func press(_ played: Bool) {
        shown = played
        pending += 1
    }

    /// `confirmed` is the title's mark now, which another press can have
    /// changed, or nil when the server didn't take this one. The newest press
    /// stays on screen until it has its own answer.
    mutating func finish(confirmed: Bool?) {
        pending -= 1
        if let confirmed { saved = confirmed }
        if pending == 0 { shown = saved }
    }

    /// Marked, here or anywhere else.
    mutating func marked(_ mark: CardWatchedMarks.Mark, over serverValue: Bool?) {
        saved = mark.played
        if pending == 0 { shown = mark.shown(over: serverValue) }
    }

    /// The server answered again.
    mutating func refreshed() {
        saved = nil
        if pending == 0 { shown = nil }
    }
}

/// Saves Mark as Watched from a poster outside Home's rows, for the profile
/// it was chosen in only, and lets go of what the change made stale.
@MainActor
enum CardWatchedMark {
    private struct SaveKey: Hashable {
        let scope: String?
        let contentId: String
    }

    private static var lastSaves: [SaveKey: (id: UUID, task: Task<Bool, Never>)] = [:]

    /// Whether a poster offers it: films only. One press on a series, a
    /// season or a collection would mark every episode in it.
    static func isOffered(mediaType: String?, contentId: String?) -> Bool {
        guard let mediaType, let contentId, !contentId.isEmpty else { return false }
        return VividMediaType.isMovieLibrary(mediaType)
    }

    /// Runs one title's changes one at a time, in the order asked, so a
    /// second press can't overtake the first.
    static func inOrder(contentId: String, _ save: @escaping @MainActor () async -> Bool) async -> Bool {
        let key = SaveKey(scope: VividCacheScope.current, contentId: contentId)
        let previous = lastSaves[key]?.task
        let id = UUID()
        let task = Task { @MainActor in
            _ = await previous?.value
            return await save()
        }
        lastSaves[key] = (id, task)
        let saved = await task.value
        if lastSaves[key]?.id == id { lastSaves[key] = nil }
        return saved
    }

    /// The same for a change that throws.
    static func ordered(contentId: String, _ change: @escaping @MainActor () async throws -> Void) async throws {
        var failure: (any Error)?
        _ = await inOrder(contentId: contentId) {
            do {
                try await change()
                return true
            } catch {
                failure = error
                return false
            }
        }
        if let failure { throw failure }
    }

    /// Sends a mark, for the profile it was chosen in, once the title's
    /// earlier ones are done, and brings its downloaded copy into line. With
    /// a `card`, iPhone and iPad offer Undo once the server has it.
    static func send(contentId: String, played: Bool, card: Card? = nil,
                     api: VividAPI = .shared, tokens: TokenStore = .shared) async throws {
        let scope = VividCacheScope.current
        #if os(iOS)
        let press = CardUndo.shared.press(contentId)
        do {
            try await sendInOrder(contentId: contentId, played: played, card: card, scope: scope, press: press, api: api, tokens: tokens)
        } catch {
            CardUndo.shared.failed(press)
            throw error
        }
        #else
        try await ordered(contentId: contentId) {
            guard let auth = await tokens.captureOrdinaryRequestAuth(),
                  scope == VividCacheScope.current else { throw HTTPError.requestIdentityChanged }
            try await api.setWatched(contentId: contentId, played: played, expectedAuth: auth)
        }
        #endif
    }

    #if os(iOS)
    private static func sendInOrder(contentId: String, played: Bool, card: Card?, scope: String?, press: CardUndo.Press,
                                    api: VividAPI, tokens: TokenStore) async throws {
        try await ordered(contentId: contentId) {
            guard let auth = await tokens.captureOrdinaryRequestAuth(),
                  scope == VividCacheScope.current else { throw HTTPError.requestIdentityChanged }
            guard played, let card, VividMediaType.isDirectlyPlayable(card.type) else {
                try await api.setWatched(contentId: contentId, played: played, expectedAuth: auth)
                return await updateDownload(
                    .init(contentId: contentId, seriesId: nil, seasonNumber: nil), played: played, auth: auth
                )
            }
            // Asked beside the mark, never ahead of it. An answer that comes
            // from after the mark is told apart, and then there's no Undo.
            let prepared = WatchedUndoReads.shared.take(contentId, scope: scope)
            let before = prepared.map { state in Task.detached { () -> [SavedWatchState]? in state } }
                ?? Task.detached { await watchState(of: contentId, .besideMark, auth: auth, api: api) }
            do {
                try await api.setWatched(contentId: contentId, played: true, expectedAuth: auth) { markedAt in
                    Task { @MainActor in
                        // Read at once: anything played before it would pass
                        // for the mark's own work.
                        async let after = watchState(of: contentId, .afterChange, auth: auth, api: api)
                        guard let before = await before.value, let marked = await after,
                              let undo = WatchedUndo(contentId: contentId, auth: auth, before: before, marked: marked,
                                                      markedAt: markedAt) else { return }
                        CardUndo.shared.show(offer(undo, card: card, scope: scope), for: press)
                    }
                }
            } catch {
                before.cancel()
                throw error
            }
            await updateDownload(.init(contentId: contentId, seriesId: nil, seasonNumber: nil), played: true, auth: auth)
        }
    }
    #endif

    /// What Undo needs from the card a mark was made on.
    struct Card: Sendable {
        /// The film, or an episode's series.
        let title: String
        /// Undo is for films and episodes. Taking back a whole series' mark
        /// would unwatch episodes seen before it.
        let type: String
        let lists: MediaItemUserState?
        /// Made as the mark is chosen.
        let madeAt = Date()
    }

    #if os(iOS)
    /// A slow answer means no Undo, not a slow mark.
    nonisolated static func watchState(
        of contentId: String, _ moment: VividAPI.WatchStateMoment, auth: CapturedOrdinaryRequestAuth, api: VividAPI
    ) async -> [SavedWatchState]? {
        await ThemeSongFiles.withDeadline(seconds: 4) {
            await api.watchState(of: contentId, moment, expectedAuth: auth)
        }
    }

    /// Undo for a mark just saved. It waits its turn among the title's marks,
    /// so one made meanwhile has the last word. The cards hear about it
    /// through `CardWatchedMarks`, as they do about any mark.
    static func offer(
        _ undo: WatchedUndo, card: Card, scope: String?,
        send: @escaping @MainActor (_ undo: WatchedUndo, _ tries: WatchedUndoTries) async throws -> SavedWatchState = {
            try await VividAPI.shared.undoWatched($0, tries: $1)
        }
    ) -> CardUndo.Offer {
        let contentId = undo.contentId
        let tries = WatchedUndoTries()
        return CardUndo.Offer(contentId: contentId, title: card.title, change: .watched, scope: scope) {
            let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
            // A failed one can have put some of it back already.
            defer {
                if scope == VividCacheScope.current {
                    dropStaleCopies(contentId: contentId, played: undo.before.first?.played ?? false)
                    refreshHome()
                    CardUndo.Offer.refreshWidgets()
                    // Its page can have been opened since.
                    NotificationCenter.default.post(name: .titlePagesShouldRefresh, object: contentId)
                }
            }
            var isWatched = true
            try await ordered(contentId: contentId) {
                do {
                    let now = try await send(undo, tries)
                    isWatched = now.played
                    await restoreDownload(now, undo: undo)
                } catch let partly as PartlyUndone {
                    await restoreDownload(partly.state, undo: undo)
                    throw partly
                }
            }
            guard !isWatched, let lists = card.lists, lists.inWatchlist, VividMediaType.isMovieLibrary(card.type),
                  scope == VividCacheScope.current, MediaServerProvider.active == .silo else { return }
            let isBack: @MainActor ([Duration]) async -> Bool = { waits in
                await CardWatchedMarks.shared.returnToWatchlist(
                    contentId: contentId, isFavorite: lists.isFavorite, scope: scope, markedAt: card.madeAt, waits: waits,
                    isListed: { try await VividAPI.shared.isInWatchlist(contentId: $0, expectedAuth: undo.auth) },
                    add: { id, isFavorite in
                        // In turn with the title's marks: Silo takes it off
                        // again for a newer one, which has to come after.
                        await inOrder(contentId: id) {
                            let marks = CardWatchedMarks.shared
                            guard marks.isLatest(id, played: false), !marks.isTakenOffByHand(id, since: card.madeAt) else { return false }
                            return await marks.putBack(id, server: undo.auth.account.serverId, profile: undo.auth.profileId ?? "") {
                                await PersonalListSync.setWatchlist(
                                    contentId: id, isFavorite: isFavorite, inWatchlist: true, expectedAuth: undo.auth, isUndo: true)
                            }
                        }
                    }
                )
            }
            Task {
                guard await !isBack([.zero, .milliseconds(2_500), .seconds(10)]) else { return }
                CardUndo.shared.failedLate(.init(contentId: contentId, title: card.title, change: .watched, scope: scope) {
                    // Silo has long finished, so one look settles it.
                    guard await isBack([.zero]) else { throw HTTPError.invalidResponse }
                })
            }
        }
    }

    /// The mark cleared the downloaded copy's own place with the server's, so
    /// it takes what the server has `now`, which can be a newer one.
    private static func restoreDownload(_ now: SavedWatchState, undo: WatchedUndo) async {
        guard let profile = undo.auth.profileId,
              CardWatchedMarks.shared.isLatest(
                undo.contentId, played: now.played, server: undo.auth.account.serverId, profile: profile)
        else { return }
        let scope = DownloadScope(serverId: undo.auth.account.serverId, profileId: profile)
        await DownloadManager.shared.changeState(of: scope) {
            $0.applyUndo(contentId: undo.contentId, position: now.position, played: now.played)
        }
    }
    #endif

    #if os(iOS)
    /// A mark's tracker exports run before this, and the title can have been
    /// marked again meanwhile: the newer mark has the last word.
    static func updateDownload(_ target: ItemDetailRequests.WatchedTarget, played: Bool, auth: CapturedOrdinaryRequestAuth) async {
        guard let profile = auth.profileId,
              CardWatchedMarks.shared.isLatest(target.contentId, played: played, server: auth.account.serverId, profile: profile)
        else { return }
        await DownloadManager.shared.changeState(of: DownloadScope(serverId: auth.account.serverId, profileId: profile)) {
            $0.applyWatchedChange(target, played: played)
        }
    }
    #endif

    /// The time in a reply's `Date` header.
    nonisolated static func serverTime(_ headers: [String: String]) -> Date? {
        guard let text = headers["date"] else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .gmt
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return format.date(from: text)
    }

    /// How the title is marked now, or nil when the server didn't take it, so
    /// the card goes back. `lists` are what the card says about the title.
    static func save(contentId: String, played: Bool, lists: MediaItemUserState, card: Card? = nil) async -> Bool? {
        let scope = VividCacheScope.current
        let refreshHome = StartupContentPrefetcher.homeRefreshAfterPlaybackWrite()
        guard (try? await send(contentId: contentId, played: played, card: card)) != nil else { return nil }
        // The mark is that profile's; another one's caches aren't stale.
        guard scope == VividCacheScope.current else { return played }
        let now = CardWatchedMarks.shared.played(contentId, since: .distantPast) ?? played
        dropStaleCopies(contentId: contentId, played: now)
        refreshHome()
        checkWatchlist(contentId: contentId, played: played, lists: lists)
        return now
    }

    /// See `CardWatchedMarks.checkWatchlist`. Only a saved film can leave.
    static func checkWatchlist(contentId: String, played: Bool, lists: MediaItemUserState) {
        guard played, lists.inWatchlist, MediaServerProvider.active == .silo else { return }
        Task { await CardWatchedMarks.shared.checkWatchlist(contentId: contentId, isFavorite: lists.isFavorite) }
    }

    /// Drops the copies kept between visits that a watched mark made stale:
    /// the title's page, and the first pages of lists that show it or leave
    /// watched titles out. What's on screen stays where it is.
    static func dropStaleCopies(contentId: String, played: Bool) {
        let cache = ResponseCache.shared
        cache.remove(CacheKey.itemDetail(contentId))
        cache.remove(CacheKey.itemWatchDetail(contentId))
        cache.remove(CacheKey.itemStartedVersion(contentId))
        cache.remove(CacheKey.recommendations)
        for prefix in ["browse:", "tvlibrary:", "collection:", "personal:"] {
            cache.removeAll(withPrefix: prefix)
        }
        #if os(tvOS)
        ItemDetailCache.shared.markStaleFamily(contentId: contentId)
        ItemDetailCache.shared.titleChanges.send(TVTitleStateChange(contentId: contentId, played: played))
        #endif
    }
}

#if os(iOS)
/// A film's or episode's state read as its card's menu opens, so a mark
/// chosen from it can be undone however quickly the server takes the mark.
/// Only one that arrived before the mark is sent counts.
@MainActor
final class WatchedUndoReads {
    static let shared = WatchedUndoReads()
    /// Longer than that and it could have been played elsewhere meanwhile.
    static let lifetime: Duration = .seconds(5)

    private var latest: (contentId: String, scope: String?, state: [SavedWatchState], at: ContinuousClock.Instant)?
    private var reading: Task<Void, Never>?

    func prepare(_ contentId: String, api: VividAPI = .shared, tokens: TokenStore = .shared) {
        latest = nil
        reading?.cancel()
        let scope = VividCacheScope.current
        reading = Task {
            guard let auth = await tokens.captureOrdinaryRequestAuth(), scope == VividCacheScope.current,
                  let state = await CardWatchedMark.watchState(of: contentId, .beforeMark, auth: auth, api: api),
                  !Task.isCancelled else { return }
            latest = (contentId, scope, state, .now)
        }
    }

    /// The state for a mark about to be sent, once.
    func take(_ contentId: String, scope: String?) -> [SavedWatchState]? {
        defer {
            reading?.cancel()
            latest = nil
        }
        guard let latest, latest.contentId == contentId, latest.scope == scope,
              latest.at.duration(to: .now) < Self.lifetime else { return nil }
        return latest.state
    }
}

extension DownloadStoreFile {
    /// Puts back a downloaded copy's place after its watched mark was undone.
    /// One still waiting to be sent is newer.
    mutating func applyUndo(contentId: String, position: Double, played: Bool) {
        guard var saved = localProgress[contentId], saved.position <= 0,
              !progressQueue.contains(where: { $0.mediaItemId == contentId }) else { return }
        saved.position = position
        saved.completed = played
        saved.updatedAt = Date()
        localProgress[contentId] = saved
    }
}
#endif

extension SectionItem {
    /// The card's lists, with what was just done to the Watchlist.
    @MainActor
    private var listsNow: MediaItemUserState? {
        userState.map {
            MediaItemUserState(played: $0.played, isFavorite: $0.isFavorite,
                               inWatchlist: CardWatchedMarks.shared.isListed(contentId, inRow: $0.inWatchlist))
        }
    }

    /// The card a mark is made on, for Undo.
    @MainActor
    var markedCard: CardWatchedMark.Card {
        let series = type.lowercased() == "episode" ? seriesTitle : nil
        return CardWatchedMark.Card(title: series ?? title, type: type, lists: listsNow)
    }

    /// A film marked from Home can leave Silo's Watchlist (`checkWatchlist`).
    @MainActor
    func checkWatchlistAfterMark(played: Bool) {
        guard VividMediaType.isMovieLibrary(type), let listsNow else { return }
        CardWatchedMark.checkWatchlist(contentId: contentId, played: played, lists: listsNow)
    }
}
