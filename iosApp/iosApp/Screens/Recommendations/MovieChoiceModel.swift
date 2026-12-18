import Foundation
import Observation

enum MovieChoiceSource: String, CaseIterable {
    case library, unwatched, watchlist, favourites
}

@MainActor
@Observable
final class MovieChoiceModel {
    var minutes: Int?
    var genre: String?
    var source = MovieChoiceSource.library
    private(set) var genres: [String] = []
    private(set) var detail: ItemDetail?
    private(set) var runtimeMinutes: Int?
    private(set) var isLoading = false
    private(set) var isSaved = false
    private(set) var isSaving = false
    private(set) var saveFailed = false
    private(set) var exhausted = false
    private(set) var failed = false
    private(set) var hasMore = false

    private var auth: CapturedOrdinaryRequestAuth?
    private var catalogue: MovieChoiceCatalogue?
    private var choice = MovieChoice()
    private var batch: [BrowseItem] = []
    private var version: FileVersion?
    private var favourite = false
    private var generation = 0
    private var lastSource: MovieChoiceSource?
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
            catalogue = nil
            genres = []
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
        lastSource == source && choice.genre == genre && choice.maxMinutes == minutes
    }

    func start() async {
        guard await validateViewer(), !Task.isCancelled else { return }
        if sameFilters, detail != nil || failed || exhausted || hasMore { return }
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
        pending = nil
        detail = nil
        batch = []
        catalogue = nil
        lastSource = source
        choice = MovieChoice(maxMinutes: minutes, genre: genre, unwatched: source == .unwatched)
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
        var filters = CatalogFilterState()
        if let genre { filters.genres = [genre] }
        switch source {
        case .library: break
        case .watchlist: filters.watchStatus = .watchlist
        case .favourites: filters.watchStatus = .favorited
        case .unwatched: filters.watchStatus = .unwatched
        }
        let pages = MovieChoiceCatalogue(auth: current, provider: .active, filters: filters)
        catalogue = pages
        async let available = genres.isEmpty ? try? pages.genres() : genres
        await search(turn: turn, pages: pages, auth: current)
        let values = await available
        if !Task.isCancelled, let values,
           await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: current) != nil,
           catalogue === pages {
            genres = Array(Set(values)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    func another() async {
        guard await validateViewer(), let catalogue, let auth, sameFilters, !isLoading else { return }
        generation += 1
        await search(turn: generation, pages: catalogue, auth: auth)
    }

    // Limit work per tap even when a time limit rules out a large library.
    // Keep the cursor and untried candidates for the next tap.
    private func search(turn: Int, pages: MovieChoiceCatalogue, auth: CapturedOrdinaryRequestAuth) async {
        isLoading = true
        failed = false
        hasMore = false
        saveFailed = false
        defer { if generation == turn { isLoading = false } }
        do {
            var reads = 0
            var checks = 0
            while generation == turn, sameFilters {
                try Task.checkCancellation()
                if checks >= 8 { break }
                guard let item = pending ?? choice.take(from: batch) else {
                    if reads >= 4 { break }
                    let next = try await pages.nextPage()
                    guard generation == turn else { return }
                    guard let next else {
                        detail = nil
                        exhausted = shown
                        return
                    }
                    batch = next
                    reads += 1
                    continue
                }
                // Keep the candidate until its reads finish. A transient error
                // retries only this title, preserving the cursor and tried IDs.
                pending = item
                checks += 1
                let result: ItemDetail
                do {
                    result = try await pages.detail(for: item)
                } catch HTTPError.http(404, _) {
                    guard generation == turn else { return }
                    pending = nil
                    continue
                }
                guard generation == turn else { return }
                guard let file = choice.version(in: result) else { pending = nil; continue }
                // Silo can omit per-user flags on a catalogue row.
                let state: MediaItemUserState
                if let userState = item.userState {
                    state = userState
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
                version = file
                if let seconds = file.duration, seconds > 0, seconds < Double(Int.max) {
                    runtimeMinutes = Int(ceil(seconds / 60))
                } else {
                    runtimeMinutes = result.runtime.flatMap { $0 > 0 ? $0 : nil }
                }
                favourite = state.isFavorite
                isSaved = state.inWatchlist
                detail = result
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
        let saved = await PersonalListSync.setWatchlist(
            contentId: detail.contentId, isFavorite: favourite, inWatchlist: true, expectedAuth: auth
        )
        guard await validateViewer(), generation == turn else { return }
        isSaved = saved
        saveFailed = !saved
    }

    func play(router: AppRouter) async {
        let turn = generation
        guard await validateViewer(), !Task.isCancelled, turn == generation,
              let detail, let version, !isLoading, sameFilters else { return }
        // Let the player read the latest resume position from watch detail.
        let limit = minutes.map {
            MoviePlaybackLimit(contentId: detail.contentId, fileId: version.fileId, minutes: $0)
        }
        router.presentPlayer(contentId: detail.contentId, fileId: version.fileId,
                             movieLimit: limit, posterURL: detail.posterUrl, backdropURL: detail.backdropUrl)
    }
}
