import Foundation
import Observation

enum MovieChoiceSource: String, CaseIterable {
    case library, unwatched, watchlist, favourites
}

@MainActor
@Observable
final class MovieChoiceModel {
    var minutes: Int?
    var mediaType = BrowseMediaType.mixed
    var studio: String?
    var network: String?
    private var brands = MovieChoice.Brands()
    var studios: [String] { brands.labels(.studio) }
    var networks: [String] { brands.labels(.network) }
    private(set) var episode: ItemDetail?
    var genre: String?
    /// One of `libraries`, or nil for all of them.
    var libraryId: Int?
    /// A rating the server reports, as it writes it.
    var contentRating: String?
    /// The profile's film and series libraries, in the order it arranged.
    private(set) var libraries: [Library] = []
    var libraryName: String? { libraries.first { $0.id == libraryId }?.name }
    private(set) var contentRatings: [String] = []
    var languageCode: String?
    private var originalCodes = Set<String>()
    private var audioCodes = Set<String>()
    private(set) var usesAudioLanguage = false

    var languageOptions: [PlaybackLanguageOption] {
        let codes = usesAudioLanguage ? audioCodes : originalCodes
        if !MediaServerProvider.active.usesNativeUser, !codes.isEmpty {
            return codes.sorted().map { PlaybackLanguageOption(code: $0, label: PlaybackLanguageOption.label(forCode: $0)) }
                .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        }
        return PlaybackLanguageOption.options(for: .playbackAudioLanguage, currentValue: languageCode,
                                              runtimeValues: codes.sorted())
    }

    private var language: MovieChoice.Language? {
        languageCode.map { usesAudioLanguage ? .audio($0) : .original($0) }
    }
    var source = MovieChoiceSource.library
    private var loadedFacets = false
    /// The library the filter options were read for.
    private var facetsLibraryId: Int?
    @ObservationIgnored private var facetTask: Task<Void, Never>?
    @ObservationIgnored private var libraryTask: Task<Void, Never>?
    private(set) var genres: [String] = []
    private(set) var detail: ItemDetail?
    private(set) var runtimeMinutes: Int?
    private(set) var isLoading = false
    private(set) var isSaved = false
    private var needsWatchlistCheck = false
    private(set) var isSaving = false
    private(set) var saveFailed = false
    private(set) var exhausted = false
    private(set) var failed = false
    private(set) var hasMore = false

    private static var recent: (account: RefreshAccountIdentity, profile: String?, history: MovieChoice.History)?
    private var auth: CapturedOrdinaryRequestAuth?
    private var catalogue: MovieChoiceCatalogue?
    private var choice = MovieChoice()
    private var interests: MovieChoice.Interests?
    private var reachedEnd = false
    private var seeded = false
    private var batch: [BrowseItem] = []
    private(set) var version: FileVersion?
    private var favourite = false
    private var currentItem: BrowseItem?
    var canHide: Bool { choice.feedback != nil && currentItem != nil && detail != nil }
    var canResetHidden: Bool { choice.feedback?.isEmpty == false }

    enum Reason {
        case saved, favourite, genre(String), watched(String), brand(String), rated, unwatched, library
    }

    var reason: Reason {
        guard let item = currentItem else { return .library }
        if isSaved { return .saved }
        if favourite { return .favourite }
        switch interests?.evidence(for: item) {
        case .savedGenre(let name): return .genre(name)
        case .watchedGenre(let name): return .watched(name)
        case .studio(let name), .network(let name): return .brand(name)
        case .highlyRated: return .rated
        default: break
        }
        if source == .unwatched || detail?.userData?.played == false || item.userState?.played == false {
            return .unwatched
        }
        return .library
    }

    func hide() async {
        let turn = generation
        guard await validateViewer(), turn == generation, !Task.isCancelled, sameFilters,
              !isLoading, !isSaving, canHide, let currentItem else { return }
        choice.feedback?.hide(currentItem)
        await another()
    }

    func resetHidden() async {
        let turn = generation
        guard await validateViewer(), turn == generation, !Task.isCancelled,
              !isLoading, !isSaving, canResetHidden else { return }
        choice.feedback?.reset()
        await restart()
    }
    private var generation = 0
    private var lastSource: MovieChoiceSource?
    private var lastLibraryId: Int?
    private var lastContentRating: String?
    private var shown = false
    private var pending: BrowseItem?
    private(set) var expired = false

    /// Close this push if its profile or PIN proof has changed. Never
    /// continue paging or retry a write as a different viewer.
    @discardableResult
    func validateViewer() async -> Bool {
        guard let auth else { return !expired }
        let current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth)
        guard !expired else { return false }
        guard current != nil, ServerRegistry.shared.activeServerId == auth.account.serverId,
              ServerRegistry.shared.activeProfileId == auth.profileId else {
            generation += 1
            expired = true
            detail = nil
            pending = nil
            batch = []
            currentItem = nil
            interests = nil
            choice = MovieChoice()
            cancelFacets()
            catalogue = nil
            genres = []
            libraries = []
            contentRatings = []
            brands = .init()
            episode = nil
            originalCodes = []
            audioCodes = []
            isLoading = false
            return false
        }
        return true
    }

    func retry() async {
        if catalogue == nil {
            await restart()
        } else {
            await another()
        }
    }

    private var sameFilters: Bool {
        choice.mediaType == mediaType && choice.studio == studio && choice.network == network &&
        lastSource == source && lastLibraryId == libraryId && lastContentRating == contentRating &&
        choice.genre == genre && choice.maxMinutes == minutes && choice.language == language
    }

    func start() async {
        guard await validateViewer(), !Task.isCancelled else { return }
        if sameFilters, detail != nil || failed || exhausted || hasMore {
            if let catalogue { loadFacets(for: catalogue) }
            return
        }
        await restart()
    }

    func restart() async {
        guard await validateViewer(), !Task.isCancelled else { return }
        generation += 1
        let turn = generation
        isLoading = true
        failed = false
        exhausted = false
        hasMore = false
        shown = false
        reachedEnd = false
        seeded = false
        interests = nil
        pending = nil
        detail = nil
        batch = []
        cancelFacets()
        catalogue = nil
        lastSource = source
        lastLibraryId = libraryId
        lastContentRating = contentRating
        // Each library has its own genres and ratings, so the last one's
        // aren't offered while these load, or if they can't be read.
        if facetsLibraryId != libraryId {
            loadedFacets = false
            facetsLibraryId = libraryId
            genres = [genre].compactMap { $0 }
            contentRatings = [contentRating].compactMap { $0 }
        }
        episode = nil
        choice = MovieChoice(maxMinutes: minutes, genre: genre, unwatched: source == .unwatched,
                             language: language, mediaType: mediaType, studio: studio, network: network)
        let current: CapturedOrdinaryRequestAuth?
        if let auth {
            current = await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth)
        } else {
            current = await TokenStore.shared.captureOrdinaryRequestAuth()
        }
        guard turn == generation else { return }
        guard !Task.isCancelled else { isLoading = false; return }
        guard let current, current.account.serverId == ServerRegistry.shared.activeServerId,
              current.profileId == ServerRegistry.shared.activeProfileId else {
            failed = true
            isLoading = false
            return
        }
        auth = current
        if let recent = Self.recent, recent.account == current.account, recent.profile == current.profileId {
            choice.history = recent.history
        } else {
            Self.recent = nil
        }
        if let account = TVSavedAccountStore.shared.activeAccount, account.serverID == current.account.serverId {
            choice.feedback = MovieChoice.Feedback(serverID: account.id, profileID: current.profileId ?? "")
        } else if let profile = current.profileId, !profile.isEmpty {
            choice.feedback = MovieChoice.Feedback(serverID: current.account.serverId, profileID: profile)
        }
        if languageCode == nil, MediaServerProvider.active.usesNativeUser {
            usesAudioLanguage = originalCodes.isEmpty
        }
        var filters = CatalogFilterState()
        // Alphabetical pages can contain hundreds of related events.
        filters.sort = .releaseDate
        let cached = StudiosNetworksStore.shared.pickerMatches(serverID: current.account.serverId,
                                                               profileID: current.profileId)
        brands.include(studios: [], networks: [], cached: cached)
        // Observed server tags are only a sample. Match the full set of
        // brand aliases locally, including titles known only to the cache.
        if let id = MovieChoice.Brands.id(studio) {
            choice.studioMatches = Set(cached[id] ?? [])
        }
        if let id = MovieChoice.Brands.id(network) {
            choice.networkMatches = Set(cached[id] ?? [])
        }
        if let genre { filters.genres = [genre] }
        if let contentRating { filters.contentRatings = [contentRating] }
        if case .original(let code) = language, !MediaServerProvider.active.usesNativeUser {
            filters.originalLanguages = [code]
        }
        switch source {
        case .library: break
        case .watchlist: filters.watchStatus = .watchlist
        case .favourites: filters.watchStatus = .favorited
        case .unwatched: filters.watchStatus = .unwatched
        }
        let pages = MovieChoiceCatalogue(auth: current, provider: .active, filters: filters, mediaType: mediaType,
                                         libraryId: libraryId)
        catalogue = pages
        await search(turn: turn, pages: pages, auth: current)
    }

    func cancelFacets() {
        facetTask?.cancel()
        facetTask = nil
        libraryTask?.cancel()
        libraryTask = nil
    }

    // Filter options are optional. A slow retry must not keep the page's
    // Play, Another or Save actions locked after a suggestion is ready.
    private func loadFacets(for pages: MovieChoiceCatalogue) {
        // On its own, so a slow or failed one doesn't hold up the rest.
        if libraries.isEmpty, libraryTask == nil, catalogue === pages, !Task.isCancelled {
            libraryTask = Task { [weak self] in
                await self?.loadLibraries(for: pages)
                if !Task.isCancelled { self?.libraryTask = nil }
            }
        }
        guard !loadedFacets, facetTask == nil, catalogue === pages, !Task.isCancelled else { return }
        facetTask = Task { [weak self] in
            let values = try? await pages.facets()
            guard !Task.isCancelled, let self, self.catalogue === pages else { return }
            self.facetTask = nil
            guard let values, await self.validateViewer(), !Task.isCancelled,
                  self.catalogue === pages else { return }
            self.applyFacets(values)
        }
    }

    /// The Library menu is optional too, and only useful with a choice.
    private func loadLibraries(for pages: MovieChoiceCatalogue) async {
        guard libraries.isEmpty, let auth else { return }
        let found: [Library]
        if let cached = ResponseCache.shared.get(CacheKey.userLibraries, as: LibrariesResponse.self) {
            found = cached.libraries
        } else {
            found = (try? await VividAPI.shared.libraries(expectedAuth: auth))?.libraries ?? []
        }
        guard !Task.isCancelled, await validateViewer(), catalogue === pages else { return }
        libraries = LibraryRowOrderStore.shared.ordered(found).filter {
            $0.isMovieLibrary || $0.isSeriesLibrary || $0.isMixedLibrary
        }
    }

    private func applyFacets(_ values: CatalogFilters) {
        loadedFacets = true
        if !MediaServerProvider.active.usesNativeUser {
            brands.include(studios: values.studios, networks: values.networks)
            let codes = (values.originalLanguages ?? []).filter { MovieChoice.Language.base($0) != nil }
            originalCodes = Set(codes)
            if let languageCode { originalCodes.insert(languageCode) }
        }
        // A choice made in another library stays listed, so it can be cleared.
        genres = Array(Set(values.genres + [genre].compactMap { $0 }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var ratings = values.contentRatings.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if let contentRating, !ratings.contains(contentRating) { ratings.append(contentRating) }
        contentRatings = ratings
    }

    func another() async {
        guard await validateViewer(), let catalogue, let auth, sameFilters, !isLoading else { return }
        generation += 1
        await search(turn: generation, pages: catalogue, auth: auth)
    }

    // Limit work per tap even when a time limit rules out a large library.
    // Keep the cursor and untried candidates for the next tap.
    private func search(turn: Int, pages: MovieChoiceCatalogue, auth: CapturedOrdinaryRequestAuth) async {
        loadFacets(for: pages)
        isLoading = true
        failed = false
        hasMore = false
        saveFailed = false
        defer { if generation == turn { isLoading = false } }
        do {
            // Overlap the three optional list samples with catalogue paging.
            let cached = interests
            async let sample = cached == nil ? pages.interests() : nil
            var reads = 0
            var checks = 0
            while generation == turn, sameFilters {
                try Task.checkCancellation()
                if checks >= 8 { break }
                // One extra batch for a pool of related titles, never for
                // an empty search. The first catalogue page is already cached.
                let needsVariety = !batch.isEmpty && batch.count < 160 && !choice.hasVariety(in: batch)
                if pending == nil, !reachedEnd, reads < (needsVariety ? 5 : 4),
                   batch.count < 40 || needsVariety || (batch.count < 160 && choice.needsOtherType(in: batch)) {
                    let next = try await pages.nextPage()
                    guard generation == turn else { return }
                    guard let next else {
                        reachedEnd = true
                        continue
                    }
                    brands.include(studios: next.flatMap { $0.studios ?? [] },
                                   networks: next.flatMap { $0.networks ?? [] })
                    if MediaServerProvider.active.usesNativeUser {
                        originalCodes.formUnion(next.compactMap { MovieChoice.Language.base($0.originalLanguage) })
                        if languageCode == nil { usesAudioLanguage = originalCodes.isEmpty }
                    }
                    var ids = Set(batch.map(\.contentId))
                    batch.append(contentsOf: next.filter { choice.eligible($0) && ids.insert($0.contentId).inserted })
                    reads += 1
                    continue
                }
                if !seeded {
                    let loaded = await sample
                    try Task.checkCancellation()
                    guard generation == turn, sameFilters, await validateViewer(), generation == turn else { return }
                    if let profile = cached ?? loaded {
                        interests = profile
                        choice.interests = profile
                        choice.prefersDiscovery = source == .library || source == .unwatched
                    }
                    seeded = true
                    // A watched row without user flags may have filled the
                    // outstanding type before the history sample arrived.
                    batch.removeAll { !choice.eligible($0) }
                    continue
                }
                guard let item = pending ?? choice.take(from: batch) else {
                    detail = nil
                    exhausted = reachedEnd && shown
                    hasMore = !reachedEnd
                    return
                }
                batch.removeAll { $0.contentId == item.contentId }
                // Keep the candidate until its reads finish. A transient error
                // retries only this title, preserving the cursor and tried IDs.
                pending = item
                checks += 1
                let result: ItemDetail
                let nextEpisode: ItemDetail?
                do {
                    result = try await pages.detail(for: item)
                    guard generation == turn else { return }
                    if VividMediaType.isSeries(result.type) {
                        // A series requires additional season and episode reads.
                        checks += 2
                        nextEpisode = try await MovieChoiceEpisode.resolve(series: result, auth: auth)
                    } else {
                        nextEpisode = nil
                    }
                } catch HTTPError.http(404, _) {
                    guard generation == turn else { return }
                    pending = nil
                    continue
                }
                guard generation == turn else { return }
                if MediaServerProvider.active.usesNativeUser,
                   let code = MovieChoice.Language.base(result.originalLanguage) {
                    originalCodes.insert(code)
                    if languageCode == nil { usesAudioLanguage = false }
                }
                guard let file = choice.version(in: result, catalogueLanguage: item.originalLanguage,
                                                episode: nextEpisode, catalogueItem: item) else {
                    pending = nil
                    continue
                }
                if usesAudioLanguage {
                    audioCodes.formUnion((file.audioTracks ?? []).compactMap { MovieChoice.Language.base($0.language) })
                }
                // Silo can omit per-user flags on a catalogue row.
                let state: MediaItemUserState
                var unknownWatchlist = false
                // A prefetched row can outlive a list edit on another device.
                if source != .watchlist, source != .favourites, let userState = item.userState {
                    state = userState
                } else if source == .watchlist {
                    let saved = try await VividAPI.shared.isInWatchlist(contentId: item.contentId, expectedAuth: auth)
                    var liked = item.userState?.isFavorite
                    if saved && liked == nil {
                        liked = try? await VividAPI.shared.isFavorite(contentId: item.contentId, expectedAuth: auth)
                    }
                    state = MediaItemUserState(isFavorite: liked ?? false, inWatchlist: saved)
                } else if source == .favourites {
                    let liked = try await VividAPI.shared.isFavorite(contentId: item.contentId, expectedAuth: auth)
                    guard generation == turn, sameFilters, !Task.isCancelled else { return }
                    guard liked else {
                        pending = nil
                        continue
                    }
                    let saved = try? await VividAPI.shared.isInWatchlist(contentId: item.contentId, expectedAuth: auth)
                    unknownWatchlist = saved == nil
                    state = MediaItemUserState(isFavorite: true, inWatchlist: saved ?? false)
                } else {
                    async let saved = VividAPI.shared.isInWatchlist(contentId: item.contentId, expectedAuth: auth)
                    async let liked = VividAPI.shared.isFavorite(contentId: item.contentId, expectedAuth: auth)
                    state = try await MediaItemUserState(isFavorite: liked, inWatchlist: saved)
                }
                guard await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil
                else { throw HTTPError.requestIdentityChanged }
                guard generation == turn, sameFilters, !Task.isCancelled else { return }
                pending = nil
                if source == .watchlist && !state.inWatchlist { continue }
                if source == .favourites && !state.isFavorite { continue }
                episode = nextEpisode
                version = file
                if let seconds = file.duration, seconds > 0, seconds < Double(Int.max) {
                    runtimeMinutes = Int(ceil(seconds / 60))
                } else {
                    runtimeMinutes = (nextEpisode ?? result).runtime.flatMap { $0 > 0 ? $0 : nil }
                }
                favourite = state.isFavorite
                needsWatchlistCheck = unknownWatchlist
                isSaved = state.inWatchlist
                currentItem = item
                detail = result
                choice.didShow(item)
                Self.recent = (auth.account, auth.profileId, choice.history)
                shown = true
                return
            }
            guard generation == turn else { return }
            detail = nil
            hasMore = true
        } catch {
            guard await validateViewer(), generation == turn, !Task.isCancelled else { return }
            detail = nil
            failed = true
        }
    }

    func save() async {
        guard !isSaved, !isSaving, !isLoading, sameFilters, let auth, let detail else { return }
        let turn = generation
        isSaving = true
        defer { isSaving = false }
        if needsWatchlistCheck {
            let current = try? await VividAPI.shared.isInWatchlist(contentId: detail.contentId, expectedAuth: auth)
            guard await validateViewer(), generation == turn, sameFilters, !Task.isCancelled else { return }
            guard let current else { saveFailed = true; return }
            needsWatchlistCheck = false
            if current {
                isSaved = true
                saveFailed = false
                return
            }
        }
        let saved = await PersonalListSync.setWatchlist(
            contentId: detail.contentId, isFavorite: favourite, inWatchlist: true, expectedAuth: auth
        )
        guard await validateViewer(), generation == turn else { return }
        isSaved = saved
        saveFailed = !saved
    }

    /// Opens the player on the choice. `viewerStart` is when the viewer
    /// pressed Play, taken at the press: this runs a moment later and its
    /// checks can take a while, and a playback hold that began meanwhile
    /// keeps the title paused.
    func play(router: AppRouter, viewerStart: ViewerStartStamp) async {
        let turn = generation
        guard await validateViewer(), !Task.isCancelled, turn == generation,
              let detail, let version, !isLoading, sameFilters else { return }
        // Let the player read the latest resume position from watch detail.
        let target = episode ?? detail
        let limit = minutes.map {
            MoviePlaybackLimit(contentId: target.contentId, fileId: version.fileId, minutes: $0)
        }
        router.presentPlayer(contentId: target.contentId, fileId: version.fileId,
                             movieLimit: limit, posterURL: detail.posterUrl, backdropURL: detail.backdropUrl,
                             viewerStart: viewerStart)
    }

    #if DEBUG
    /// For tests: `detail` in `version` is the choice on the page, as a
    /// finished search with the current filters leaves it.
    func debugShow(_ detail: ItemDetail, version: FileVersion) {
        lastSource = source
        lastLibraryId = libraryId
        lastContentRating = contentRating
        choice = MovieChoice(maxMinutes: minutes, genre: genre, unwatched: source == .unwatched,
                             language: language, mediaType: mediaType, studio: studio, network: network)
        self.detail = detail
        self.version = version
    }
    #endif
}
