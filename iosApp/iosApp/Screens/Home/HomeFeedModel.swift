import Foundation
import Observation

/// Home's rows and their loading, refreshing and error state, plus the
/// card actions that change them.
@Observable @MainActor
final class HomeViewModel {
    var sections: [ResolvedSection] = [] {
        didSet {
            #if os(iOS)
            // The Home Screen widgets show Continue Watching and Next Up.
            if sections != oldValue { HomeScreenSurfaces.homeSectionsDidChange(sections, readFor: sectionsSession) }
            #endif
        }
    }
    var isLoading = false
    var isRefreshing = false
    var error: ErrorState?
    private(set) var actionError: ErrorState?
    /// True once this Home knows its rows: the server answered, or a refresh
    /// failed and the rows it already had stay. Until then an empty list only
    /// means the first answer is still on its way.
    private(set) var hasSettled = false

    private let dismissContinueWatchingRequest: (
        _ contentId: String, _ progressUpdatedAt: String, _ auth: CapturedOrdinaryRequestAuth?
    ) async throws -> Void
    private let dismissNextUpRequest: (
        _ contentId: String, _ seriesId: String, _ auth: CapturedOrdinaryRequestAuth?
    ) async throws -> Void
    private let setWatchedRequest: (
        _ contentId: String, _ played: Bool, _ auth: CapturedOrdinaryRequestAuth?
    ) async throws -> Void
    #if os(iOS)
    // Undo on iPhone and iPad. Tests put their own in.
    @ObservationIgnored var undoDismissalRequest: @MainActor (
        _ contentId: String, _ nextUp: Bool, _ auth: CapturedOrdinaryRequestAuth
    ) async throws -> Void
    @ObservationIgnored var stateBeforeWatched: (
        _ contentId: String, _ auth: CapturedOrdinaryRequestAuth
    ) async -> StateBeforeWatched?
    @ObservationIgnored var showUndo: @MainActor (CardUndo.Offer) -> Void
    #endif
    private let fetchHomeSections: () async throws -> SectionsResponse
    private let recentHomeSections: @MainActor () -> RecentHomeSections?
    private let currentScope: @MainActor () -> String?
    private let captureAuth: @MainActor () async -> CapturedOrdinaryRequestAuth?

    @ObservationIgnored private var dismissalsInFlight = Set<String>()
    @ObservationIgnored private var watchedUpdatesInFlight = Set<String>()
    @ObservationIgnored private var refreshPending = false
    /// Moves on whenever a running fetch's answer has gone stale.
    @ObservationIgnored private var fetchGeneration = 0
    @ObservationIgnored private var hasEnteredHome = false
    #if os(iOS)
    /// The session the latest fetched rows were asked for, so rows that land
    /// after a profile switch never reach the widgets as the new profile's.
    @ObservationIgnored private var sectionsSession: HomeWidgetPublisher.Session?
    #endif
    /// When the fallback refresh is due; see `HomeRefreshSchedule`.
    @ObservationIgnored private(set) var refreshSchedule = HomeRefreshSchedule()
    /// The Home cache entry's removal generation when the rows on screen
    /// were asked for. Once it moves on, something such as a watchlist
    /// change has dropped them, and the next entry reloads.
    @ObservationIgnored private var rowsCacheGeneration: Int?
    /// Ends the fallback loop's current wait, so a failure that brings the
    /// next try forward is picked up straight away. The number identifies
    /// the wait, so a loop that's ending never clears a newer loop's.
    @ObservationIgnored private var fallbackWait: (id: Int, interrupt: () -> Void)?
    @ObservationIgnored private var fallbackWaitCount = 0

    // The `VividAPI` defaults are `@Sendable` because complete concurrency
    // checking rejects a non-Sendable default that calls another actor from
    // a main-actor initialiser. They stay nonisolated, as they were before.
    init(
        dismissContinueWatching: @escaping (
            _ contentId: String, _ progressUpdatedAt: String, _ auth: CapturedOrdinaryRequestAuth?
        ) async throws -> Void = { @Sendable in
            try await VividAPI.shared.dismissContinueWatchingItem(contentId: $0, progressUpdatedAt: $1, expectedAuth: $2)
        },
        dismissNextUp: @escaping (
            _ contentId: String, _ seriesId: String, _ auth: CapturedOrdinaryRequestAuth?
        ) async throws -> Void = { @Sendable in
            try await VividAPI.shared.dismissNextUpItem(contentId: $0, seriesId: $1, expectedAuth: $2)
        },
        setWatched: ((
            _ contentId: String, _ played: Bool, _ auth: CapturedOrdinaryRequestAuth?
        ) async throws -> Void)? = nil,
        fetchHomeSections: @escaping () async throws -> SectionsResponse = {
            try await StartupContentPrefetcher.fetchHomeSections()
        },
        recentHomeSections: @escaping @MainActor () -> RecentHomeSections? = {
            StartupContentPrefetcher.currentHomeSections
        },
        fallbackInterval: Duration? = nil,
        currentScope: @escaping @MainActor () -> String? = { VividCacheScope.current },
        captureAuth: @escaping @MainActor () async -> CapturedOrdinaryRequestAuth? = {
            await TokenStore.shared.captureOrdinaryRequestAuth()
        }
    ) {
        self.currentScope = currentScope
        self.captureAuth = captureAuth
        dismissContinueWatchingRequest = dismissContinueWatching
        dismissNextUpRequest = dismissNextUp
        setWatchedRequest = setWatched ?? { @Sendable in
            try await VividAPI.shared.setWatched(contentId: $0, played: $1, expectedAuth: $2)
        }
        #if os(iOS)
        undoDismissalRequest = { try await VividAPI.shared.undoDismissal(contentId: $0, nextUp: $1, expectedAuth: $2) }
        // A stand-in for the mark reads nothing from the server either.
        stateBeforeWatched = setWatched != nil ? { @Sendable _, _ in nil } : { @Sendable in
            await CardWatchedMark.stateBefore(contentId: $0, auth: $1)
        }
        showUndo = { CardUndo.shared.show($0) }
        #endif
        self.fetchHomeSections = fetchHomeSections
        self.recentHomeSections = recentHomeSections
        #if os(tvOS)
        let onTelevision = true
        #else
        let onTelevision = false
        #endif
        refreshSchedule = HomeRefreshSchedule(
            fallbackInterval: fallbackInterval ?? HomeRefreshSchedule.fallbackInterval(for: .active, onTelevision: onTelevision)
        )

        TVHomeMetadataCache.shared.hydrate()
        if let cached = ResponseCache.shared.get(CacheKey.homeSections, as: SectionsResponse.self) {
            HomeSectionPreferences.shared.enforceVisibleRowLimit(in: cached.sections)
            sections = cached.sections.filter { !$0.items.isEmpty }
            #if os(iOS)
            // didSet doesn't run in an initialiser.
            HomeScreenSurfaces.homeSectionsDidChange(sections, readFor: nil)
            #endif
        }
    }

    var regularSections: [ResolvedSection] {
        sections.filter { !$0.items.isEmpty }
    }

    var isShowingActionError: Bool {
        get { actionError != nil }
        set { if !newValue { actionError = nil } }
    }

    // MARK: Refreshing

    /// Coming to Home, or back to it. Rows a Home fetch got in the last
    /// `HomeRefreshSchedule.freshFor` seconds, here or by the launch
    /// prefetch, are used as they are, while the Home cache still holds them.
    /// Otherwise the first entry reloads, and so does a return after
    /// `minimumTimeAway` or more. Apple TV waits a minute, so rows don't
    /// change under focus after a quick look at a detail page; iPhone and
    /// iPad pass zero and reload on every return. A queued refresh, a showing
    /// error, or a dropped Home cache (such as after a watchlist change)
    /// always reloads.
    func refreshForHomeEntry(sinceLastHidden hiddenAt: Date?, minimumTimeAway: TimeInterval = 60, now: Date = Date()) async {
        let cacheDropped = rowsCacheGeneration.map {
            $0 != ResponseCache.shared.removalGeneration(of: CacheKey.homeSections)
        } ?? false
        if !refreshPending, error == nil, !cacheDropped {
            if let recent = recentHomeSections(),
               HomeRefreshSchedule.isFresh(recent.fetchedAt, at: now),
               recent.fetchedAt >= refreshSchedule.lastFailureAt ?? .distantPast {
                if recent.fetchedAt > refreshSchedule.lastSuccessAt ?? .distantPast {
                    adopt(recent)
                }
                hasEnteredHome = true
                return
            }
            let returnIsStale = minimumTimeAway <= 0 || (hiddenAt.map { now.timeIntervalSince($0) >= minimumTimeAway } ?? false)
            guard !hasEnteredHome || returnIsStale else { return }
        }
        await loadSections()
        // Only rows a fetch actually returned count: cached rows kept after a
        // failed or overtaken first fetch make the next entry ask again.
        if !Task.isCancelled, error == nil, rowsCacheGeneration != nil {
            hasEnteredHome = true
        }
    }

    /// Home's fallback refresh while it stays in front: waits as
    /// `refreshSchedule` says, never less than the first retry delay, then
    /// reloads. Any refresh in the meantime, such as one after playback,
    /// moves the next one back. Returns when the task is cancelled or
    /// `isInFront` stops holding.
    /// A failed refresh from elsewhere, such as pull to refresh or a
    /// playback refresh, ends the current wait, so its retry comes on time.
    func refreshWhileInFront(
        _ isInFront: () -> Bool,
        now: () -> Date = Date.init,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        while !Task.isCancelled, isInFront() {
            let wait = max(refreshSchedule.delay(at: now()), HomeRefreshSchedule.firstRetryDelay)
            let waiting = Task { @MainActor in try await sleep(wait) }
            fallbackWaitCount &+= 1
            let id = fallbackWaitCount
            fallbackWait = (id, { waiting.cancel() })
            await withTaskCancellationHandler {
                _ = await waiting.result
            } onCancel: {
                waiting.cancel()
            }
            if fallbackWait?.id == id {
                fallbackWait = nil
            }
            guard !Task.isCancelled, isInFront() else { return }
            if refreshSchedule.delay(at: now()) == .zero {
                await loadSections()
            }
        }
    }

    /// Takes up rows a shared fetch, such as the launch prefetch, got
    /// after Home's own last fetch.
    private func adopt(_ recent: RecentHomeSections) {
        HomeSectionPreferences.shared.enforceVisibleRowLimit(in: recent.response.sections)
        HomeSectionPreferences.shared.refreshSmartRows()
        let rows = recent.response.sections.filter { !$0.items.isEmpty }
        #if os(iOS)
        sectionsSession = recent.session
        #endif
        if rows != sections {
            sections = rows
        }
        refreshSchedule.recordSuccess(at: recent.fetchedAt)
        rowsCacheGeneration = ResponseCache.shared.removalGeneration(of: CacheKey.homeSections)
        settle()
    }

    func refreshPlaybackSections(refreshImmediately: Bool = true) async {
        fetchGeneration &+= 1
        refreshPending = true
        if refreshImmediately {
            await loadSections()
        }
    }

    func loadSections() async {
        guard !isLoading, !isRefreshing else { return }
        repeat {
            refreshPending = false
            await loadOnce()
        } while refreshPending
    }

    private func loadOnce() async {
        guard !isLoading, !isRefreshing else { return }
        if sections.isEmpty {
            isLoading = true
        } else {
            isRefreshing = true
        }
        defer {
            isLoading = false
            isRefreshing = false
        }
        error = nil
        let layoutKey = HomeSectionPreferences.shared.smartLayoutKey
        let generation = fetchGeneration
        var applied = false
        defer {
            // A catalogue can still answer when the server's Home endpoint fails.
            if !applied, !Task.isCancelled, generation == fetchGeneration,
               layoutKey == HomeSectionPreferences.shared.smartLayoutKey {
                HomeSectionPreferences.shared.refreshSmartRows()
            }
        }

        do {
            try await fetchAndApply()
            applied = true
        } catch {
            // A fetch cut off by an invalidation isn't the server failing.
            if !(error is CancellationError) {
                refreshSchedule.recordFailure(at: Date())
                fallbackWait?.interrupt()
            }
            if tvHomeFailureIsAnswer(error, keepsRows: !sections.isEmpty, taskIsCancelled: Task.isCancelled) {
                settle()
            }
            guard sections.isEmpty else { return }
            let failure = ErrorState(error)
            guard failure.isTransient else {
                self.error = failure
                return
            }
            do {
                try await Task.sleep(for: .seconds(0.75))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            do {
                try await fetchAndApply()
                applied = true
            } catch {
                self.error = ErrorState(error)
            }
        }
    }

    private func fetchAndApply() async throws {
        let generation = fetchGeneration
        let layoutKey = HomeSectionPreferences.shared.smartLayoutKey
        #if os(iOS)
        let session = HomeWidgetPublisher.currentSession()
        #endif
        let cacheGeneration = ResponseCache.shared.removalGeneration(of: CacheKey.homeSections)
        let response = try await fetchHomeSections()
        guard layoutKey == HomeSectionPreferences.shared.smartLayoutKey else { return }
        refreshSchedule.recordSuccess(at: Date())
        rowsCacheGeneration = cacheGeneration
        // A playback refresh, dismissal or watched change while this was in
        // flight makes the answer stale.
        guard generation == fetchGeneration else { return }
        HomeSectionPreferences.shared.enforceVisibleRowLimit(in: response.sections)
        HomeSectionPreferences.shared.refreshSmartRows()
        let rows = response.sections.filter { !$0.items.isEmpty }
        #if os(iOS)
        sectionsSession = session
        #endif
        if rows != sections {
            sections = rows
        }
        error = nil
        settle()
    }

    private func settle() {
        if !hasSettled { hasSettled = true }
    }

    // MARK: Card actions

    /// `chosenScope` is the server, user and profile the card was tapped
    /// under; nil reads the current one. Nothing is sent for another.
    func dismissContinueWatchingItem(_ item: SectionItem, chosenIn chosenScope: String? = nil) async {
        let contentId = item.contentId
        let scope = chosenScope ?? currentScope()
        let send: (CapturedOrdinaryRequestAuth?) async throws -> Void
        var change: (String, [ResolvedSection]) -> [ResolvedSection]
        if let stamp = item.dismissalStamp {
            send = { [dismissContinueWatchingRequest] in try await dismissContinueWatchingRequest(contentId, stamp, $0) }
            change = HomeSectionsMutation.removingContinueWatchingItem(contentId:from:)
        } else if let seriesId = item.dismissalSeriesID ?? item.seriesId, !seriesId.isEmpty {
            send = { [dismissNextUpRequest] in try await dismissNextUpRequest(contentId, seriesId, $0) }
            change = HomeSectionsMutation.removingNextUpItem(contentId:from:)
        } else {
            return
        }
        if let seriesID = item.dismissalSeriesID {
            change = { _, rows in HomeSectionsMutation.removingShow(seriesID, from: rows) }
        }
        guard dismissalsInFlight.insert(contentId).inserted else { return }
        defer { dismissalsInFlight.remove(contentId) }

        actionError = nil
        // Checked after the capture, so a switch before it stops here and one
        // after it makes the request itself refuse.
        let auth = await captureAuth()
        guard scope == currentScope() else { return }
        do {
            try await send(auth)
        } catch {
            guard scope == currentScope() else { return }
            actionError = ErrorState(error)
            return
        }
        // The rows on screen may be another profile's by now.
        guard scope == nil || scope == currentScope() else { return }
        StartupContentPrefetcher.invalidateHomeSectionsInFlight()
        fetchGeneration &+= 1
        // That cut off any load under way, so it goes again. Otherwise a Home
        // this empties before its first answer wouldn't settle until the
        // fallback retry.
        if isLoading || isRefreshing { refreshPending = true }
        let before = sections
        sections = change(contentId, sections)
        updateCachedSections { change(contentId, $0) }
        TVHomeMetadataCache.shared.store(SectionsResponse(sections: sections))
        item.removalChangedItsPlace()
        guard let auth else { return }
        #if os(iOS)
        let after = sections
        showUndo(.removal(
            of: contentId, nextUp: item.dismissalStamp == nil, auth: auth, scope: scope, send: undoDismissalRequest,
            undone: { [weak self] in
                item.removalChangedItsPlace()
                self?.putBack(from: before, after: after)
            }
        ))
        #endif
        // Clearing several versions can take more than this card off the row.
        if MediaServerProvider.active == .jellyfin,
           await JellyfinClearedPlaces.shared.states(of: contentId, auth: auth)?.count ?? 0 > 1 {
            await refreshPlaybackSections()
        }
    }

    @discardableResult
    func setWatched(_ item: SectionItem, played: Bool) async -> Bool {
        let contentId = item.contentId
        guard watchedUpdatesInFlight.insert(contentId).inserted else { return false }
        defer { watchedUpdatesInFlight.remove(contentId) }

        actionError = nil
        let scope = currentScope()
        // Checked after the capture, as for a removal.
        let auth = await captureAuth()
        guard scope == currentScope() else { return false }
        #if os(iOS)
        CardUndo.shared.withdraw(contentId: contentId)
        var saved: StateBeforeWatched?
        // Not a series: its mark covers episodes that were watched already.
        if played, let auth, VividMediaType.isDirectlyPlayable(item.type) {
            saved = await stateBeforeWatched(contentId, auth)
        }
        #endif
        do {
            try await setWatchedRequest(contentId, played, auth)
        } catch {
            guard scope == currentScope() else { return false }
            actionError = ErrorState(error)
            return false
        }
        // The rows on screen may be another profile's by now.
        guard scope == currentScope() else { return true }
        CardWatchedMark.dropStaleCopies(contentId: contentId, played: played)
        StartupContentPrefetcher.invalidateHomeSectionsInFlight()
        fetchGeneration &+= 1
        #if os(iOS)
        let before = sections
        #endif
        if played {
            sections = HomeSectionsMutation.removingCompletedItem(contentId: contentId, from: sections)
            updateCachedSections { HomeSectionsMutation.removingCompletedItem(contentId: contentId, from: $0) }
        }
        TVHomeMetadataCache.shared.store(SectionsResponse(sections: sections))
        #if os(iOS)
        if let saved {
            let after = sections
            showUndo(CardWatchedMark.undoOffer(saved, scope: scope, undone: { [weak self] in
                self?.putBack(from: before, after: after)
            }))
        }
        #endif
        await refreshPlaybackSections()
        return true
    }

    #if os(iOS)
    /// Undo: the cards a change took off go back to their places at once.
    /// Home is asked for again straight after, so the server has the last word.
    private func putBack(from before: [ResolvedSection], after: [ResolvedSection]) {
        fetchGeneration &+= 1
        if isLoading || isRefreshing { refreshPending = true }
        sections = HomeSectionsMutation.puttingBack(before, after: after, into: sections)
        TVHomeMetadataCache.shared.store(SectionsResponse(sections: sections))
    }
    #endif

    private func updateCachedSections(_ change: ([ResolvedSection]) -> [ResolvedSection]) {
        ResponseCache.shared.update(CacheKey.homeSections, as: SectionsResponse.self) { response in
            response = SectionsResponse(sections: change(response.sections))
        }
    }
}

extension SectionItem {
    /// Whether the card's menu offers removal from Continue Watching. Silo
    /// takes any card. Emby can only hide a title that's part watched, not an
    /// episode Next Up put there. Jellyfin hides nothing: the title's place is
    /// cleared, so it needs one too.
    var canLeaveContinueWatching: Bool { canLeaveContinueWatching(on: .active) }

    func canLeaveContinueWatching(on provider: MediaServerProvider) -> Bool {
        switch provider {
        case .silo: true
        case .emby, .jellyfin: (positionSeconds ?? 0) > 0
        }
    }

    /// What a Continue Watching removal is sent with. Without one, the card
    /// goes to Next Up's removal instead, which only Silo has. Emby and
    /// Jellyfin read nothing from it and can leave the last played date out,
    /// so there a part-watched title without one counts as having an empty one.
    var dismissalStamp: String? { dismissalStamp(on: .active) }

    func dismissalStamp(on provider: MediaServerProvider) -> String? {
        progressUpdatedAt ?? (provider.usesNativeUser && canLeaveContinueWatching(on: provider) ? "" : nil)
    }

    /// Sends the removal from a row's own page, for the server, user and
    /// profile the card was tapped under only. Returns that sign-in, for Undo.
    @MainActor @discardableResult
    func dismissFromContinueWatching(chosenIn scope: String?) async throws -> CapturedOrdinaryRequestAuth? {
        let auth = await TokenStore.shared.captureOrdinaryRequestAuth()
        guard scope == VividCacheScope.current else { throw HTTPError.requestIdentityChanged }
        if let stamp = dismissalStamp {
            try await VividAPI.shared.dismissContinueWatchingItem(
                contentId: contentId, progressUpdatedAt: stamp, expectedAuth: auth
            )
        } else if let series = dismissalSeriesID {
            try await VividAPI.shared.dismissNextUpItem(contentId: contentId, seriesId: series, expectedAuth: auth)
        }
        if scope == VividCacheScope.current { removalChangedItsPlace() }
        return auth
    }

    /// Jellyfin's removal and its Undo change the title's saved place, so the
    /// pages kept for it are out of date. Silo and Emby only hide the card.
    @MainActor
    func removalChangedItsPlace() {
        guard MediaServerProvider.active == .jellyfin else { return }
        CardWatchedMark.dropPagesShowingPlace(contentId: contentId, seriesId: seriesId)
    }

    /// Whether removing the card takes its whole show off, until it's played
    /// again. Silo and Emby both hide by show, never one episode. Jellyfin
    /// clears the one episode's place.
    var dismissesShow: Bool { dismissesShow(on: .active) }

    func dismissesShow(on provider: MediaServerProvider) -> Bool {
        provider != .jellyfin && (VividMediaType.isSeries(type) || type.lowercased() == "episode")
    }

    var dismissalSeriesID: String? {
        guard dismissesShow else { return nil }
        if VividMediaType.isSeries(type) { return contentId }
        return seriesId?.isEmpty == false ? seriesId : nil
    }
}

/// Removes an item from the rows it no longer belongs in, leaving every
/// other row as it was.
enum HomeSectionsMutation {
    static func removingContinueWatchingItem(contentId: String, from sections: [ResolvedSection]) -> [ResolvedSection] {
        removing(contentId, from: sections, inTypes: ["continue_watching", "in_progress"])
    }

    static func removingNextUpItem(contentId: String, from sections: [ResolvedSection]) -> [ResolvedSection] {
        removing(contentId, from: sections, inTypes: ["continue_watching", "in_progress", "next_up"])
    }

    static func removingCompletedItem(contentId: String, from sections: [ResolvedSection]) -> [ResolvedSection] {
        removing(contentId, from: sections, inTypes: ["continue_watching", "in_progress", "next_up"])
    }

    static func removingShow(_ seriesID: String, from sections: [ResolvedSection]) -> [ResolvedSection] {
        removing(seriesID, from: sections, inTypes: ["continue_watching", "in_progress", "next_up"], wholeShow: true)
    }

    /// Undoes a removal: whatever `before` had and `after` didn't goes back
    /// into the same row of `sections`, at the place it had. A row that has
    /// gone since, or has the card again, is left as it is.
    static func puttingBack(_ before: [ResolvedSection], after: [ResolvedSection],
                            into sections: [ResolvedSection]) -> [ResolvedSection] {
        sections.map { section in
            guard let was = before.first(where: { $0.id == section.id }),
                  let left = after.first(where: { $0.id == section.id }) else { return section }
            let kept = Set(left.items.map(\.contentId))
            var items = section.items
            var added = 0
            for (index, item) in was.items.enumerated()
            where !kept.contains(item.contentId) && !items.contains(where: { $0.contentId == item.contentId }) {
                items.insert(item, at: min(index, items.count))
                added += 1
            }
            guard added > 0 else { return section }
            return section.with(items: items, totalCount: section.totalCount.map { $0 + added })
        }
    }

    private static func removing(_ contentId: String, from sections: [ResolvedSection], inTypes types: Set<String>,
                                 wholeShow: Bool = false) -> [ResolvedSection] {
        sections.map { section in
            guard types.contains(section.sectionType.lowercased()) else { return section }
            let remaining = section.items.filter {
                wholeShow ? $0.dismissalSeriesID != contentId : $0.contentId != contentId
            }
            let removed = section.items.count - remaining.count
            guard removed > 0 else { return section }
            return section.with(items: remaining, totalCount: section.totalCount.map { max(0, $0 - removed) })
        }
    }
}

private extension ResolvedSection {
    func with(items: [SectionItem], totalCount: Int?) -> ResolvedSection {
        ResolvedSection(
            id: id, sectionType: sectionType, title: title, featured: featured, itemLimit: itemLimit,
            totalCount: totalCount, isCustom: isCustom, customized: customized, items: items
        )
    }
}
