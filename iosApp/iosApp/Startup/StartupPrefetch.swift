import Foundation

/// The shared fetches behind launch, sign-in and the first screens: the
/// profile list, Home, the user's libraries and Browse's first page. Every
/// caller asking while one is running shares it. A reset that covers a fetch
/// makes its waiting callers throw `CancellationError`, even when the request
/// itself succeeds.
@MainActor
enum StartupContentPrefetcher {
    private static let profileFetches = SharedFetches<[UserProfile]>()
    private static let homeFetches = SharedFetches<HomeFlight>()
    private static let libraryFetches = SharedFetches<LibrariesResponse>()
    private static let browseFetches = SharedFetches<CatalogResponse>()

    /// Bumped by each kind of reset. A caller compares them with the values
    /// it saw when it called.
    private struct Generations {
        var all = 0
        var profile = 0
        var home = 0
    }

    private static var generations = Generations()

    /// What the last shared Home fetch returned. Cleared by every reset or
    /// invalidation that would have cut that fetch off.
    private(set) static var latestHomeSections: RecentHomeSections?
    /// The Home cache entry's removal generation when that fetch stored it.
    private static var latestHomeCacheGeneration = 0
    private static var latestHomeScope: String?

    static func hasFreshHome(for scope: String?, at now: Date) -> Bool {
        guard let scope, scope == latestHomeScope, let recent = currentHomeSections else { return false }
        return HomeRefreshSchedule.isFresh(recent.fetchedAt, at: now)
    }

    /// The last shared Home fetch, while the Home cache entry it stored has
    /// not been removed since, so Home's first showing right after the
    /// launch prefetch takes these rows up instead of asking again. Anything
    /// that drops the cached Home rows to make the next visit fetch fresh,
    /// such as a watchlist change, ends this, even if the snapshot has
    /// filled the entry again since.
    static var currentHomeSections: RecentHomeSections? {
        let cache = ResponseCache.shared
        guard latestHomeCacheGeneration == cache.removalGeneration(of: CacheKey.homeSections),
              cache.get(CacheKey.homeSections, as: SectionsResponse.self) != nil
        else { return nil }
        return latestHomeSections
    }

    /// A Home answer and the Home cache entry's removal generation when its
    /// request started, so a removal while it was in flight, such as a
    /// watchlist change, still counts against it.
    private struct HomeFlight: Sendable {
        let scope: String?
        let cacheGeneration: Int
        let response: SectionsResponse
    }

    /// Stores rows a Home fetch returned in the response cache and keeps
    /// them as the latest shared fetch. `cacheGenerationAtStart` is the Home
    /// entry's removal generation when that fetch started; nil means now.
    static func rememberHomeSections(_ recent: RecentHomeSections, scope: String? = nil, cacheGenerationAtStart: Int? = nil) {
        let cache = ResponseCache.shared
        cache.set(recent.response, for: CacheKey.homeSections)
        latestHomeScope = scope
        latestHomeSections = recent
        latestHomeCacheGeneration = cacheGenerationAtStart ?? cache.removalGeneration(of: CacheKey.homeSections)
    }

    /// The resets that cut a fetch off.
    private enum ResetScope {
        case all
        case profile
        case home

        func cutsOff(from start: Generations, to now: Generations) -> Bool {
            switch self {
            case .all: now.all != start.all
            case .profile: now.profile != start.profile
            case .home: now.profile != start.profile || now.home != start.home
            }
        }
    }

    // MARK: Resets

    static func resetProfileScopedPrefetches() {
        generations.profile += 1
        latestHomeSections = nil
        homeFetches.cancelAll()
        libraryFetches.cancelAll()
        browseFetches.cancelAll()
        TVHomeMetadataCache.shared.deactivate()
    }

    static func resetAllPrefetches() {
        generations.all += 1
        profileFetches.cancelAll()
        resetProfileScopedPrefetches()
    }

    static func invalidateHomeSectionsInFlight() {
        generations.home += 1
        latestHomeSections = nil
        homeFetches.cancelAll()
    }

    /// Made before a playback or watched-state write and called after it.
    /// Does nothing once a profile-scoped reset has happened in between.
    static func homeRefreshAfterPlaybackWrite() -> @MainActor () -> Void {
        let profileGeneration = generations.profile
        return {
            guard generations.profile == profileGeneration else { return }
            invalidateHomeSectionsInFlight()
            ResponseCache.shared.remove(CacheKey.homeSections)
            NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)
        }
    }

    // MARK: Fetches

    static func fetchProfiles() async throws -> [UserProfile] {
        let profiles = try await joinFetch(profileFetches, scope: .all, phase: "profiles") {
            try await AuthService.shared.getProfiles()
        }
        ResponseCache.shared.set(profiles, for: CacheKey.profiles)
        await AuthService.shared.reconcileAvailableProfiles(profiles)
        warmAvatarArtwork(profiles)
        return profiles
    }

    static func fetchHomeSections() async throws -> SectionsResponse {
        let requestProfile = AuthService.shared.profileId
        #if os(iOS)
        let session = HomeWidgetPublisher.currentSession()
        #endif
        let flight: HomeFlight
        do {
            flight = try await joinCurrentHomeFlight()
        } catch {
            if let requestProfile {
                if indicatesInvalidProfile(error) {
                    await AuthService.shared.recoverFromInvalidProfile(expectedProfileID: requestProfile)
                } else if mayIndicateRemovedProfile(error) {
                    _ = try? await fetchProfiles()
                }
            }
            throw error
        }

        let capped = TVHomeMetadataCache.capped(flight.response)
        #if os(iOS)
        let recent = RecentHomeSections(response: capped, fetchedAt: Date(), session: session)
        #else
        let recent = RecentHomeSections(response: capped, fetchedAt: Date())
        #endif
        rememberHomeSections(recent, scope: flight.scope, cacheGenerationAtStart: flight.cacheGeneration)
        if flight.scope != nil, flight.scope == VividCacheScope.current {
            TVHomeSpotlightPreferences.shared.rememberResumeRow(in: capped.sections)
        }
        TVHomeMetadataCache.shared.store(capped)
        let seriesRowItems = capped.sections
            .filter { HomeSeriesBackdrops.applies(toSectionType: $0.sectionType) }
            .flatMap(\.items)
        if !seriesRowItems.isEmpty {
            HomeSeriesBackdrops.shared.prepare(seriesRowItems)
        }
        // Straight away: the disk check above never evicts what Home shows.
        warmHomeArtwork(HomeSectionPreferences.shared.arrangedSections(capped.sections))
        return capped
    }

    /// A Home answer no removal of the cached Home rows has overtaken. When
    /// they were dropped while a flight was out, such as by a watchlist
    /// change, its answer may predate that change, so this asks again, up
    /// to `attempts` flights in all. If every one is overtaken it throws
    /// `CancellationError` rather than hand back older rows.
    private static func joinCurrentHomeFlight(attempts: Int = 3) async throws -> HomeFlight {
        for _ in 0..<attempts {
            let flight = try await joinHomeFlight()
            if flight.cacheGeneration == ResponseCache.shared.removalGeneration(of: CacheKey.homeSections) {
                return flight
            }
        }
        throw CancellationError()
    }

    /// Joins the running Home request, or starts one that notes the Home
    /// cache entry's removal generation as it begins.
    private static func joinHomeFlight() async throws -> HomeFlight {
        try await joinFetch(homeFetches, scope: .home, phase: "home_sections") {
            let generation = ResponseCache.shared.removalGeneration(of: CacheKey.homeSections)
            return HomeFlight(
                scope: VividCacheScope.current, cacheGeneration: generation,
                response: try await AddressFollowingRead.value { try await VividAPI.shared.homeSections(expectedAuth: $0) }
            )
        }
    }

    static func fetchUserLibraries() async throws -> LibrariesResponse {
        let response = try await joinFetch(libraryFetches, scope: .profile, phase: "user_libraries") {
            // Home's saved filter rows wait for this one.
            try await AddressFollowingRead.value { try await VividAPI.shared.libraries(expectedAuth: $0) }
        }
        ResponseCache.shared.set(response, for: CacheKey.userLibraries)
        TVHomeMetadataCache.shared.storeLibraries(response)
        NotificationCenter.default.post(name: .userLibrariesDidRefresh, object: response)
        return response
    }

    /// Browse's first page, asked for exactly as the live Browse page asks,
    /// so both share one cache entry.
    static func fetchBrowseFirstPage(libraryId: Int?, state: CatalogFilterState = .none) async throws -> CatalogResponse {
        let key = CacheKey.browse(libraryId: libraryId, filterKey: state.cacheKeyFragment)
        let query = CatalogQueryBuilder.build(
            state, libraryId: libraryId, mediaType: .movie, offset: 0, limit: 60, includeType: false
        )
        let response = try await joinFetch(
            browseFetches, key: key, scope: .profile, phase: "browse_first_page", verbosity: .verbose
        ) {
            try await VividAPI.shared.catalog(query: query)
        }
        ResponseCache.shared.set(response, for: key)
        warmBrowseArtwork(response)
        return response
    }

    /// Gets the Home snapshot ready and starts the signed-in fetches. False
    /// when the task was cancelled or a profile-scoped reset happened while
    /// the snapshot was being prepared.
    static func prefetchAuthenticatedContent() async -> Bool {
        let start = generations
        await TVHomeMetadataCache.shared.prepare()
        guard !Task.isCancelled, !ResetScope.profile.cutsOff(from: start, to: generations) else { return false }
        TVHomeMetadataCache.shared.hydrate()
        Task(priority: .utility) { await StudiosNetworksStore.shared.loadIfNeeded() }
        Task(priority: .utility) { await HomeCollectionsStore.shared.loadIfNeeded() }
        Task {
            guard !ResetScope.profile.cutsOff(from: start, to: generations),
                  !hasFreshHome(for: VividCacheScope.current, at: Date()) else { return }
            _ = try? await fetchHomeSections()
        }
        Task { _ = await OverlayPrefsStore.shared.hydrateIfNeeded() }
        return true
    }

    /// The work the first route needs before it shows. False when the task
    /// was cancelled.
    static func prefetchForInitialRoute(_ state: AppRouter.AuthState) async -> Bool {
        DiagTrace.breadcrumb(
            .essential, category: .lifecycle, tag: "Startup", message: "route prefetch started",
            attrs: ["phase": .string("prefetch"), "state": .string(state.diagnosticsState)]
        )
        switch state {
        case .authenticated:
            guard await prefetchAuthenticatedContent() else { return false }
            Task { _ = try? await fetchProfiles() }
        case .needsProfile:
            Task { _ = try? await fetchProfiles() }
        case .loading, .needsServerSetup, .needsLogin:
            break
        }
        return !Task.isCancelled
    }

    // MARK: Errors

    nonisolated static func indicatesInvalidProfile(_ error: Error) -> Bool {
        guard let code = (error as? HTTPError)?.serverErrorCode else { return false }
        return code == "profile_unverified" || code == "profile_not_found"
    }

    nonisolated static func mayIndicateRemovedProfile(_ error: Error) -> Bool {
        guard let httpError = error as? HTTPError else { return false }
        return httpError.statusCode == 404 && httpError.serverErrorCode == "not_found"
    }

    /// The `reason` a failed fetch reports.
    nonisolated static func failureReason(for error: Error) -> String {
        if isCancellation(error) { return "cancelled" }
        guard let httpError = error as? HTTPError else {
            return (error as NSError).domain == NSURLErrorDomain ? "network" : "other"
        }
        if indicatesInvalidProfile(httpError) { return "invalid_profile" }
        switch httpError {
        case .serverUrlNotConfigured:
            return "no_server"
        case .requestIdentityChanged:
            return "identity_changed"
        case .network(let underlying):
            return isCancellation(underlying) ? "cancelled" : "network"
        case .decodingFailed:
            return "decode_failed"
        case .http(let statusCode, _):
            if statusCode == 401 || statusCode == 403 { return "unauthorized" }
            if (500...599).contains(statusCode) { return "server_error" }
            return "http_\(statusCode / 100)xx"
        case .invalidURL, .invalidResponse, .encodingFailed:
            return "other"
        }
    }

    nonisolated private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    // MARK: Sharing

    /// Joins the fetch in flight for `key` or starts it, then applies the
    /// reset rules. Only the caller that started the request records it.
    private static func joinFetch<Value: Sendable>(
        _ fetches: SharedFetches<Value>,
        key: String = "",
        scope: ResetScope,
        phase: String,
        verbosity: DiagnosticsVerbosity = .essential,
        request: @escaping @MainActor () async throws -> Value
    ) async throws -> Value {
        let calledAt = DispatchTime.now()
        let start = generations
        let (task, started) = fetches.join(key, request: request)
        var result = await task.result
        if scope.cutsOff(from: start, to: generations) {
            result = .failure(CancellationError())
        }
        if started {
            recordFetch(phase: phase, verbosity: verbosity, since: calledAt, error: result.failure)
        }
        return try result.get()
    }

    private static func recordFetch(phase: String, verbosity: DiagnosticsVerbosity, since mark: DispatchTime, error: Error?) {
        let reason = error.map(failureReason(for:))
        let outcome = reason == nil ? "success" : reason == "cancelled" ? "cancelled" : "failure"
        var attrs: [String: DiagLogAttributeValue] = [
            "phase": .string(phase),
            "duration_ms": .int(LaunchTimeline.milliseconds(since: mark)),
            "outcome": .string(outcome),
        ]
        if let reason { attrs["reason"] = .string(reason) }
        DiagTrace.breadcrumb(
            verbosity, level: outcome == "failure" ? .warning : .info,
            category: .lifecycle, tag: "Startup", message: "prefetch finished", attrs: attrs
        )
    }
}

extension Notification.Name {
    static let userLibrariesDidRefresh = Notification.Name("userLibrariesDidRefresh")
}

/// One request per key at a time. A request stops being shared the moment it
/// ends, so the next caller starts a fresh one.
@MainActor
private final class SharedFetches<Value: Sendable> {
    private var flights: [String: (id: UUID, task: Task<Value, Error>)] = [:]

    func join(_ key: String, request: @escaping @MainActor () async throws -> Value) -> (task: Task<Value, Error>, started: Bool) {
        if let flight = flights[key] { return (flight.task, false) }
        let id = UUID()
        let task = Task { @MainActor in
            defer { self.finish(key, id: id) }
            return try await request()
        }
        flights[key] = (id, task)
        return (task, true)
    }

    func cancelAll() {
        for flight in flights.values { flight.task.cancel() }
        flights.removeAll()
    }

    private func finish(_ key: String, id: UUID) {
        if flights[key]?.id == id { flights[key] = nil }
    }
}

private extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
