import Foundation

/// Typed calls to the app's server API. Requests are written against Silo's
/// `/api/v1` routes and go through `HTTPClient`, which signs them, maps them
/// to Silo v2 where the server needs it, and hands Emby and Jellyfin accounts
/// to their adapters. Session state comes from `TokenStore`.
///
/// A few older call sites still use the path-based `get`, `putVoid` and
/// `delete`, which route a path to the typed call for it.
actor VividAPI {
    static let shared = VividAPI()

    /// Shared with the endpoint extensions in other files.
    let http: HTTPClient
    let tokenStore: TokenStore
    /// Vivid's own `ui.*` and `nav.*` settings on Silo servers.
    let localInterfaceSettings: SiloLocalInterfaceSettings

    init(
        http: HTTPClient = .shared,
        tokenStore: TokenStore = .shared,
        localInterfaceSettings: SiloLocalInterfaceSettings = .shared
    ) {
        self.http = http
        self.tokenStore = tokenStore
        self.localInterfaceSettings = localInterfaceSettings
    }

    // MARK: - Session

    func currentServerUrl() async -> String {
        await tokenStore.getServerUrl()
    }

    func currentAccessToken() async -> String? {
        await tokenStore.getAccessToken()
    }

    /// The profile the session is acting as, or nil before one is selected.
    func currentProfileId() async -> String? {
        await tokenStore.getProfileId()
    }

    /// The server the session is signed in to, or empty before one is chosen.
    func currentServerId() async -> String {
        await tokenStore.getActiveServerId()
    }

    // MARK: - Image sizes

    /// Query entries asking a Silo server for larger artwork in every image
    /// URL it returns. Empty for Emby and Jellyfin, off tvOS, and until (or
    /// unless) `ImageSizeCapability` finds the server supports it. Concurrent
    /// callers share one capability check.
    private var imageSizeQuery: [String: String] {
        get async {
            if MediaServerProvider.active.usesNativeUser { return [:] }
            await ImageSizeCapability.shared.refresh()
            return ImageSizeCapability.shared.requestQuery
        }
    }

    /// `query` with the image size entries added. The caller's own values win.
    private func withImageSize(_ query: [String: String]) async -> [String: String] {
        query.merging(await imageSizeQuery) { caller, _ in caller }
    }

    /// `GET /api/v1/images/capability`. Servers without image sizes answer
    /// 404, which the caller reads as off.
    func imageSizeCapability() async throws -> ImageSizeCapabilityResponse {
        try await http.get("/api/v1/images/capability")
    }

    // MARK: - Path-based calls

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        let route = APIPath(path)
        if route.matches("api/v1/catalog") {
            return try cast(try await catalog(query: query))
        }
        throw APIError.unsupportedPath(path)
    }

    func putVoid(_ path: String, body: (any Encodable & Sendable)? = nil) async throws {
        let route = APIPath(path)
        if let id = route.capture("api/v1/favorites/*") {
            try await toggleFavorite(contentId: id, isFavorite: true)
            return
        }
        if let id = route.capture("api/v1/watchlist/*") {
            try await toggleWatchlist(contentId: id, isInWatchlist: true)
            return
        }
        throw APIError.unsupportedPath(path)
    }

    func delete(_ path: String) async throws {
        let route = APIPath(path)
        if let id = route.capture("api/v1/favorites/*") {
            try await toggleFavorite(contentId: id, isFavorite: false)
        } else if let id = route.capture("api/v1/watchlist/*") {
            try await toggleWatchlist(contentId: id, isInWatchlist: false)
        } else {
            throw APIError.unsupportedPath(path)
        }
    }

    // MARK: - Account and settings

    func currentUser() async throws -> UserInfo {
        let user: AuthUser = try await http.get("/api/v1/auth/me")
        return UserInfo(id: String(user.id), username: user.username, isAdmin: user.role == "admin")
    }

    /// A setting stored for the user (not the device). An unset key answers
    /// 404, which callers catch to fall back to their own default.
    func getUserSetting(key: String) async throws -> SettingEntryResponse {
        try await http.get("/api/v1/settings/\(key)")
    }

    /// The server-wide card overlay switch and default overlays.
    func overlayConfig() async throws -> OverlayConfigResponse {
        try await http.get("/api/v1/settings/overlay-config")
    }

    // MARK: - Home

    /// `expectedAuth` pins the request to that sign-in, profile and address.
    func homeSections(expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> SectionsResponse {
        #if os(iOS) || os(tvOS)
        let (askedAt, scope) = (Date(), VividCacheScope.current)
        let response: SectionsResponse = try await http.get(
            "/api/v1/home/sections", query: await imageSizeQuery, expectedAuth: expectedAuth)
        if scope == VividCacheScope.current {
            let listed = response.sections.flatMap(\.items).filter { $0.userState?.inWatchlist == true }
            await CardWatchedMarks.shared.noteListed(listed.map(\.contentId), askedAt: askedAt)
        }
        return response
        #else
        return try await http.get("/api/v1/home/sections", query: await imageSizeQuery, expectedAuth: expectedAuth)
        #endif
    }

    /// Emby only: whether the server already puts Next Up inside Continue
    /// Watching. Silo answers this through its settings instead.
    func homeNextUpMode() async throws -> HomeNextUpModeResponse {
        try await http.get("/api/v1/home/next_up_mode")
    }

    /// Both removals are sent only while `expectedAuth`, the sign-in the card
    /// was chosen under, is still the active one, and never without it.
    func dismissContinueWatchingItem(contentId: String, progressUpdatedAt: String,
                                     expectedAuth: CapturedOrdinaryRequestAuth?) async throws {
        guard let expectedAuth else { throw HTTPError.requestIdentityChanged }
        try await http.putVoid(
            "/api/v1/home/dismissals/continue_watching/\(contentId)",
            body: HomeDismissalBody(progressUpdatedAt: progressUpdatedAt), expectedAuth: expectedAuth
        )
    }

    /// Next Up episodes have no progress row, so the server keys their
    /// dismissal on the series.
    func dismissNextUpItem(contentId: String, seriesId: String,
                           expectedAuth: CapturedOrdinaryRequestAuth?) async throws {
        guard let expectedAuth else { throw HTTPError.requestIdentityChanged }
        try await http.putVoid(
            "/api/v1/home/dismissals/next_up/\(contentId)",
            body: NextUpDismissalBody(seriesId: seriesId), expectedAuth: expectedAuth
        )
    }

    // MARK: - Catalogue

    /// Every catalogue list (browse, search, person credits, collection
    /// items, section pages) comes through here, so image sizes are added in
    /// one place.
    func catalog(query: [String: String]) async throws -> CatalogResponse {
        try await list("/api/v1/catalog", query: await withImageSize(query))
    }

    /// A catalogue page decoded into the caller's own shape, for fields
    /// `BrowseItem` doesn't keep, such as provider IDs.
    func catalog<Page: Decodable & Sendable>(
        query: [String: String], as _: Page.Type, expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws -> Page {
        try await list("/api/v1/catalog", query: await withImageSize(query), expectedAuth: expectedAuth)
    }

    /// A list whose titles know when they were asked for (`ListReadTime`).
    func list<Page: Decodable & Sendable>(
        _ path: String, query: [String: String], expectedAuth: CapturedOrdinaryRequestAuth? = nil
    ) async throws -> Page {
        try await ListReadTime.$asked.withValue(Date()) {
            try await http.get(path, query: query, expectedAuth: expectedAuth)
        }
    }

    /// `extras` asks an Emby or Jellyfin adapter for the title's own
    /// trailers and extras with its detail, which costs it up to two more
    /// requests. Only a page that shows them asks. Silo sends its extras
    /// without being asked, so its request is unchanged. `pageDetails` asks
    /// the same adapters for `ItemDetail.pageDetails`, at no extra request.
    func itemDetail(contentId: String, extras: Bool = false, pageDetails: Bool = false,
                    expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> ItemDetail {
        var query: [String: String] = [:]
        if MediaServerProvider.active.usesNativeUser {
            if extras { query["extras"] = "1" }
            if pageDetails { query["page_details"] = "1" }
        }
        if query.isEmpty { query = await imageSizeQuery }
        return try await http.get("/api/v1/catalog/items/\(contentId)", query: query, expectedAuth: expectedAuth)
    }

    func catalogFilters(libraryId: Int?, includeTechnical: Bool = true,
                        expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> CatalogFilters {
        var query: [String: String] = [:]
        if let libraryId { query["library_id"] = String(libraryId) }
        // Adds the resolution, audio and subtitle filters.
        if includeTechnical { query["include_technical"] = "true" }
        return try await http.get("/api/v1/catalog/filters", query: query, expectedAuth: expectedAuth)
    }

    /// `expectedAuth` pins the request to that sign-in and profile, as
    /// series monitoring does.
    func seasons(seriesId: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> SeasonsResponse {
        try await http.get("/api/v1/catalog/series/\(seriesId)/seasons", query: await imageSizeQuery,
                           expectedAuth: expectedAuth)
    }

    /// `jellyfinResumeEpisodeId` only goes to Jellyfin, which uses it to
    /// find the season's resume point.
    func episodes(seriesId: String, seasonNumber: Int, jellyfinResumeEpisodeId: String? = nil,
                  expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> EpisodesResponse {
        var query = await imageSizeQuery
        if MediaServerProvider.active == .jellyfin, let jellyfinResumeEpisodeId {
            query["resume_episode_id"] = jellyfinResumeEpisodeId
        }
        return try await http.get("/api/v1/catalog/series/\(seriesId)/seasons/\(seasonNumber)/episodes", query: query,
                                  expectedAuth: expectedAuth)
    }

    /// Every episode of a series in one request, which only Emby and Jellyfin
    /// answer. Silo lists them a season at a time.
    func wholeSeriesEpisodes(seriesId: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> EpisodesResponse {
        try await http.get("/api/v1/catalog/series/\(seriesId)/episodes", expectedAuth: expectedAuth)
    }

    /// Every original file of one episode. Emby lists one source per
    /// episode, so download menus ask for the rest; Silo and Jellyfin
    /// already list them all, so this is empty for them.
    func episodeFiles(contentId: String) async throws -> [EpisodeFile] {
        guard MediaServerProvider.active == .emby else { return [] }
        let response: EpisodeFilesResponse = try await http.get("/api/v1/catalog/items/\(contentId)/files")
        return response.files
    }

    func watchDetail(contentId: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> WatchDetail {
        try await http.get("/api/v1/watch/\(contentId)", query: await imageSizeQuery, expectedAuth: expectedAuth)
    }

    /// Subtitles Silo stores for a file (downloaded, uploaded or made by its
    /// AI), which the catalogue's tracks leave out.
    func storedSubtitles(fileID: Int) async throws -> SiloStoredSubtitleList {
        try await http.get("/api/v1/subtitles/\(fileID)")
    }

    func person(id: Int) async throws -> Person {
        try await http.get("/api/v1/people/\(id)")
    }

    func refreshPerson(id: Int) async throws -> PersonRefreshQueuedResponse {
        try await http.post("/api/v1/people/\(id)/refresh")
    }

    func personCatalogItems(
        personId: Int,
        type: String?,
        offset: Int,
        limit: Int,
        snapshot: String? = nil
    ) async throws -> CatalogResponse {
        var query = [
            "source": "person",
            "person_id": String(personId),
            "offset": String(offset),
            "limit": String(limit),
            "sort": "year",
            "order": "desc",
        ]
        if let type { query["type"] = type }
        if let snapshot { query["snapshot"] = snapshot }
        return try await catalog(query: query)
    }

    // MARK: - Libraries

    func libraries(expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> LibrariesResponse {
        let libraries: [Library] = try await http.get("/api/v1/user/libraries", expectedAuth: expectedAuth)
        return LibrariesResponse(libraries: libraries)
    }

    func libraryCollections(libraryId: Int) async throws -> LibraryCollectionsResponse {
        let wire: LibraryCollectionsWireResponse = try await http.get("/api/v1/library/\(libraryId)/collections")
        return LibraryCollectionsResponse(collections: wire.collections, sections: wire.sections)
    }

    /// `libraryCollections` for a page that reads every library. The library
    /// list is the account's, so it can name a library this profile can't
    /// see, which Silo answers with 404: that reads as no collections.
    func visibleLibraryCollections(libraryId: Int) async throws -> LibraryCollectionsResponse {
        do {
            return try await libraryCollections(libraryId: libraryId)
        } catch where Self.isNotFound(error) {
            return LibraryCollectionsResponse(collections: [], sections: [])
        }
    }

    /// The profile's own collections, shaped like library collections. A
    /// server without personal collections answers 404, which reads as none.
    func personalCollections(profileID: String?) async throws -> [LibraryCollection] {
        do {
            let personal = try await collections().collections ?? []
            return personal.map { LibraryCollection(personal: $0, profileID: profileID) }
        } catch where Self.isNotFound(error) {
            return []
        }
    }

    nonisolated static func isNotFound(_ error: Error) -> Bool {
        if let error = error as? HTTPError { return error.statusCode == 404 }
        if case .httpError(404)? = error as? APIError { return true }
        return false
    }

    func libraryCollectionItems(
        libraryId: Int,
        collectionId: String,
        offset: Int = 0,
        limit: Int = 60,
        snapshot: String? = nil,
        includeTotal: Bool = false
    ) async throws -> CatalogResponse {
        try await collectionCatalog(
            kind: .regular, collectionId: collectionId, offset: offset,
            limit: limit, snapshot: snapshot, includeTotal: includeTotal
        )
    }

    /// A personal collection's items through the catalogue, which fills them
    /// in. `/api/v1/collections/{id}/items` only returns bare join rows.
    func userCollectionItems(
        collectionId: String,
        offset: Int = 0,
        limit: Int = 60,
        snapshot: String? = nil,
        includeTotal: Bool = false
    ) async throws -> CatalogResponse {
        try await collectionCatalog(
            kind: .userCollections, collectionId: collectionId, offset: offset,
            limit: limit, snapshot: snapshot, includeTotal: includeTotal
        )
    }

    private func collectionCatalog(
        kind: LibraryCollectionKind,
        collectionId: String,
        offset: Int,
        limit: Int,
        snapshot: String?,
        includeTotal: Bool
    ) async throws -> CatalogResponse {
        var query = [
            "source": kind.catalogSource,
            "collection_id": collectionId,
            "offset": String(offset),
            "limit": String(limit),
        ]
        if let snapshot { query["snapshot"] = snapshot }
        if !includeTotal { query["include_total"] = "false" }
        return try await catalog(query: query)
    }

    // MARK: - Personal lists

    // These build their own query rather than going through `catalog`, so
    // each adds image sizes itself.

    func favorites(offset: Int, limit: Int) async throws -> CatalogResponse {
        try await list("/api/v1/favorites", query: await withImageSize(page(offset, limit)))
    }

    func watchlist(offset: Int, limit: Int) async throws -> CatalogResponse {
        try await list("/api/v1/watchlist", query: await withImageSize(page(offset, limit)))
    }

    /// Favourites or the watchlist, or on Emby and Jellyfin the watch
    /// history, in the caller's own shape.
    func personalList<Page: Decodable & Sendable>(
        _ list: PersonalList, limit: Int, as _: Page.Type, expectedAuth: CapturedOrdinaryRequestAuth?
    ) async throws -> Page {
        try await http.get("/api/v1/\(list.rawValue)", query: await withImageSize(page(0, limit)), expectedAuth: expectedAuth)
    }

    enum PersonalList: String, Sendable { case favorites, watchlist, history }

    /// The server answers 204 for a favourite and 404 otherwise.
    func isFavorite(contentId: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> Bool {
        try await http.exists("/api/v1/favorites/\(contentId)", expectedAuth: expectedAuth)
    }

    func isInWatchlist(contentId: String, expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws -> Bool {
        try await http.exists("/api/v1/watchlist/\(contentId)", expectedAuth: expectedAuth)
    }

    /// With `expectedAuth`, the request is sent only while that account and
    /// profile are still the ones in use.
    func toggleFavorite(contentId: String, isFavorite: Bool,
                        expectedAuth: CapturedOrdinaryRequestAuth? = nil) async throws {
        if isFavorite {
            try await http.putVoid("/api/v1/favorites/\(contentId)", expectedAuth: expectedAuth)
        } else {
            try await http.delete("/api/v1/favorites/\(contentId)", expectedAuth: expectedAuth)
        }
    }

    /// Also tells MDBList, Simkl and Trakt sync, for the account that made
    /// the change. `isUndo` is a film going back on by itself, which gives way
    /// to the viewer's own changes.
    func toggleWatchlist(contentId: String, isInWatchlist: Bool,
                         expectedAuth: CapturedOrdinaryRequestAuth? = nil, isUndo: Bool = false) async throws {
        var expectedAuth = expectedAuth
        #if os(iOS) || os(tvOS)
        let auth: CapturedOrdinaryRequestAuth?
        if let expectedAuth {
            auth = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth)
            guard auth != nil else { throw HTTPError.requestIdentityChanged }
        } else {
            auth = await tokenStore.captureOrdinaryRequestAuth()
        }
        let (server, profile) = (auth?.account.serverId ?? "", auth?.profileId ?? "")
        let marks = await CardWatchedMarks.shared
        if !isUndo, await marks.beginWatchlistChange(contentId, server: server, profile: profile) {
            // Someone else can have started watching during the wait.
            expectedAuth = expectedAuth ?? auth
        }
        #endif
        do {
            if isInWatchlist {
                try await http.putVoid("/api/v1/watchlist/\(contentId)", expectedAuth: expectedAuth)
            } else {
                try await http.delete("/api/v1/watchlist/\(contentId)", expectedAuth: expectedAuth)
            }
        } catch {
            #if os(iOS) || os(tvOS)
            if !isUndo { await marks.endWatchlistChange(contentId, isListed: nil, server: server, profile: profile) }
            #endif
            throw error
        }
        #if os(iOS) || os(tvOS)
        if isUndo {
            await marks.noteWatchlistChange(contentId, isListed: isInWatchlist, server: server, profile: profile)
        } else {
            await marks.endWatchlistChange(contentId, isListed: isInWatchlist, server: server, profile: profile)
        }
        #endif
        #if os(iOS) || os(tvOS)
        await MDBListSyncStore.shared.watchlistChanged(expected: auth)
        await SimklSyncStore.shared.watchlistChanged(expected: auth)
        await TraktSyncStore.shared.watchlistChanged(expected: auth)
        #endif
    }

    /// Marks a movie, series, season or episode watched or unwatched; the
    /// server works out the episodes. The request is pinned to the account
    /// and profile captured first, or with `expectedAuth`, sent only while
    /// that sign-in and profile are still current. Only a confirmed watch
    /// goes on to MDBList, Simkl and Trakt, dated `watchedAt`. `onSaved` runs
    /// as soon as the server has the mark, before they're told, with the
    /// server's own time when it gives one (Silo).
    func setWatched(contentId: String, played: Bool, watchedAt: Date = Date(),
                    expectedAuth: CapturedOrdinaryRequestAuth? = nil, onSaved: (@Sendable (_ serverTime: Date?) -> Void)? = nil) async throws {
        #if os(iOS) || os(tvOS)
        let captured: CapturedOrdinaryRequestAuth?
        if let expectedAuth {
            captured = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth)
        } else {
            captured = await tokenStore.captureOrdinaryRequestAuth()
        }
        guard let auth = captured, let profile = auth.profileId else { throw HTTPError.requestIdentityChanged }
        let identity = HTTPRequestIdentity(
            serverId: auth.account.serverId,
            serverURL: auth.account.serverURL,
            profileId: profile,
            clientFamily: "apple",
            credentialGenerationID: auth.account.credentialGenerationID
        )
        let reply = try await http.requestData(
            method: played ? "POST" : "DELETE",
            path: "/api/v1/watched/\(contentId)",
            requestIdentity: identity
        )
        WatchedMarkChange.post(contentId: contentId, played: played, auth: auth)
        onSaved?(CardWatchedMark.serverTime(reply.headers))
        if played { await sendWatchToTrackers(contentId: contentId, watchedAt: watchedAt, auth: auth) }
        #endif
        #if os(iOS)
        // Emby and Jellyfin series monitoring keeps the next unwatched
        // episodes, so a watched change can move it on. It only acts in the
        // loaded downloads scope, and only when that scope has a rule.
        await DownloadManager.shared.noteWatchedStateChanged()
        #endif
    }

    /// An offline watch Silo already recorded from its position: it goes on
    /// to MDBList, Simkl and Trakt as a confirmed mark does, with nothing
    /// sent to the server.
    func noteServerHasWatch(contentId: String, watchedAt: Date = Date(), expectedAuth: CapturedOrdinaryRequestAuth) async throws {
        #if os(iOS) || os(tvOS)
        guard let auth = await tokenStore.currentOrdinaryRequestAuth(matchingIdentityOf: expectedAuth) else {
            throw HTTPError.requestIdentityChanged
        }
        await sendWatchToTrackers(contentId: contentId, watchedAt: watchedAt, auth: auth)
        #endif
    }

    #if os(iOS) || os(tvOS)
    private func sendWatchToTrackers(contentId: String, watchedAt: Date, auth: CapturedOrdinaryRequestAuth) async {
        await MDBListSyncStore.shared.completedWatch(contentID: contentId, watchedAt: watchedAt, expected: auth)
        await SimklSyncStore.shared.completedWatch(contentID: contentId, watchedAt: watchedAt, expected: auth)
        await TraktSyncStore.shared.completedWatch(contentID: contentId, watchedAt: watchedAt, expected: auth)
    }
    #endif

    // --- Collections ---

    func collections() async throws -> CollectionsResponse {
        try await http.get("/api/v1/collections")
    }

    func collectionItems(collectionId: String, offset: Int, limit: Int) async throws -> CatalogResponse {
        try await http.get("/api/v1/collections/\(collectionId)/items", query: page(offset, limit))
    }

    // MARK: - Profiles

    /// The list belongs to the account, so it goes without the active
    /// profile. Silo refuses every request naming a removed profile, and this
    /// list is how `AuthService.reconcileAvailableProfiles` finds out.
    func listProfiles() async throws -> [UserProfile] {
        let response: ProfilesResponse = try await http.get("/api/v1/profiles", sendsProfile: false)
        return response.profiles.map(\.asUserProfile)
    }

    /// Checks a profile choice without changing the session; `AuthService`
    /// then commits the profile and its proof together. Emby and Jellyfin
    /// have one profile, their own user. A Silo profile without a PIN has
    /// nothing to verify (the server refuses an empty PIN), so only a PIN is
    /// sent, and its proof token returned.
    func verifyProfileSelection(profileId: String, pin: String?) async throws -> String? {
        switch MediaServerProvider.active {
        case .jellyfin:
            let connection = try await JellyfinConnection.current()
            guard profileId == connection.userID else { throw JellyfinError.signInRequired }
            return nil
        case .emby:
            let connection = try await EmbyConnection.current()
            guard profileId == connection.userID else { throw EmbyError.signInRequired }
            return nil
        case .silo:
            guard let pin, !pin.isEmpty else { return nil }
            let response: VerifyPinResponse = try await http.post(
                "/api/v1/profiles/\(profileId)/verify-pin",
                body: VerifyPinRequest(pin: pin)
            )
            guard response.valid else { throw APIError.httpError(statusCode: 401) }
            return response.profileToken
        }
    }

    func createProfile(
        name: String,
        avatarEmoji: String?,
        pin: String?,
        isChild: Bool,
        maxContentRating: String? = nil,
        libraryRestrictionsEnabled: Bool = false,
        allowedLibraryIds: [Int] = []
    ) async throws -> UserProfile {
        let body = CreateProfileRequestBody(
            name: name,
            avatar: avatarEmoji,
            pin: pin,
            isChild: isChild,
            maxContentRating: maxContentRating,
            libraryRestrictionsEnabled: libraryRestrictionsEnabled,
            allowedLibraryIds: allowedLibraryIds
        )
        let profile: Profile = try await http.post("/api/v1/profiles", body: body)
        return profile.asUserProfile
    }

    // MARK: - Playback

    func playbackV3Capability() async throws -> PlaybackV3CapabilityResponse {
        try await http.get("/api/v1/playback/capability")
    }

    /// Planning a session can be slow on heavy files (probing, starting a
    /// transcode), so starts and replans use the extended timeout. A dead
    /// server still fails fast, since a refused connection fails at once.
    func startPlaybackV3(request: PlaybackV3StartRequest) async throws -> PlaybackV3DecisionResponse {
        try await http.post("/api/v1/playback/start", body: request, timeout: .extended)
    }

    func replanPlaybackV3(sessionId: String, request: PlaybackV3ReplanRequest) async throws -> PlaybackV3DecisionResponse {
        try await http.post("/api/v1/playback/\(sessionId)/replan", body: request, timeout: .extended)
    }

    func reportPlaybackRouteEventV3(_ event: PlaybackV3RouteEvent) async throws {
        try await http.postVoid("/api/v1/playback/route-events", body: event)
    }

    func reportPlaybackProgress(sessionId: String, report: ProgressReport) async throws {
        try await http.postVoid("/api/v1/playback/\(sessionId)/progress", body: report)
    }

    func syncProgress(
        mediaItemId: String,
        position: Double,
        duration: Double,
        forceOverwrite: Bool = false
    ) async throws {
        let item = SyncProgressItem(
            mediaItemId: mediaItemId,
            position: position,
            duration: duration,
            forceOverwrite: forceOverwrite
        )
        try await http.postVoid("/api/v1/sync/progress", body: SyncProgressRequest(items: [item]))
    }

    /// Silo saves a session's position when it stops, even one the session
    /// only started from. `withoutPosition` stops it at zero, which Silo never
    /// saves, so the title keeps the position it had.
    func stopPlayback(sessionId: String, withoutPosition: Bool = false) async throws {
        let path = "/api/v1/playback/\(sessionId)"
        guard withoutPosition else { return try await http.delete(path) }
        try await http.delete(path, body: ProgressReport(position: 0, isPaused: true))
    }

    // MARK: - Helpers

    private func page(_ offset: Int, _ limit: Int) -> [String: String] {
        ["offset": String(offset), "limit": String(limit)]
    }

    private func cast<T>(_ value: Any) throws -> T {
        guard let typed = value as? T else {
            throw APIError.typeMismatch(
                expected: String(describing: T.self),
                actual: String(describing: Swift.type(of: value))
            )
        }
        return typed
    }
}

/// A watched mark the server has accepted: the viewer's own, or a title that
/// finished playing, which is told as each one is saved and not only once the
/// player closes. The same mark can be told more than once.
struct WatchedMarkChange: Sendable {
    /// A film, series, season or episode.
    let contentId: String
    let played: Bool
    /// Whose mark it is. The app can be on another server or profile by the
    /// time it's heard.
    var serverId: String?
    var profileId: String?

    static func post(contentId: String, played: Bool, auth: CapturedOrdinaryRequestAuth?) {
        let change = WatchedMarkChange(contentId: contentId, played: played, serverId: auth?.account.serverId,
                                       profileId: auth?.profileId)
        if let server = change.serverId, let profile = change.profileId {
            LiveStore.markMade(contentId, watched: played, server: server, profile: profile)
        }
        NotificationCenter.default.post(name: .watchedMarkDidChange, object: change)
    }
}

extension Notification.Name {
    static let watchedMarkDidChange = Notification.Name("vivid.watchedMarkDidChange")
}

/// A request path split at `/` (empty pieces dropped), for matching patterns
/// such as `api/v1/favorites/*`.
private struct APIPath {
    private let parts: [Substring]

    init(_ path: String) {
        parts = path.split(separator: "/")
    }

    func matches(_ pattern: String) -> Bool {
        captures(pattern) != nil
    }

    /// The single piece standing in for the pattern's `*`.
    func capture(_ pattern: String) -> String? {
        captures(pattern)?.first
    }

    private func captures(_ pattern: String) -> [String]? {
        let expected = pattern.split(separator: "/")
        guard expected.count == parts.count else { return nil }
        var captured: [String] = []
        for (want, part) in zip(expected, parts) {
            if want == "*" {
                captured.append(String(part))
            } else if want != part {
                return nil
            }
        }
        return captured
    }
}

enum APIError: LocalizedError {
    case httpError(statusCode: Int)
    case unsupportedPath(String)
    case unsupportedBody(expected: String)
    case typeMismatch(expected: String, actual: String)

    var errorDescription: String? {
        switch self {
        case .httpError(let code):
            String(localized: "Server returned status \(code)")
        case .unsupportedPath(let path):
            String(localized: "Unsupported API path: \(path)")
        case .unsupportedBody(let expected):
            String(localized: "Unsupported request body. Expected \(expected).")
        case .typeMismatch(let expected, let actual):
            String(localized: "API returned \(actual), expected \(expected).")
        }
    }
}

private struct HomeDismissalBody: Encodable {
    let progressUpdatedAt: String
}

private struct NextUpDismissalBody: Encodable {
    let seriesId: String
}
