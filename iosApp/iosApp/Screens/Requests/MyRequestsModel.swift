import Foundation

/// Loads the signed-in user's requests for My Requests, from Silo's own
/// requests or Seerr (see `MediaRequestsSource`), and cancels one.
///
/// Everything shown belongs to one account, profile and request source.
/// When any of them changes the list starts again, and a list, a further
/// page or a cancel answer that was still on its way is dropped.
@MainActor
@Observable
final class MyRequestsModel {
    /// Where the list comes from. Tests replace it.
    struct Source {
        var identity: @MainActor () -> String
        var page: @MainActor (_ cursor: String?) async throws -> MyMediaRequestsPage
        var cancel: @MainActor (MediaRequest) async throws -> MediaRequest
        var publish: @MainActor (MediaRequest) -> Void

        @MainActor
        static var live: Source {
            Source(
                identity: { MediaRequestsSource.identity },
                page: { try await MediaRequestsSource.myRequests(cursor: $0) },
                cancel: { try await MediaRequestsSource.cancel($0) },
                publish: { RequestsEventBus.shared.publish($0) }
            )
        }
    }

    private(set) var requests: [MyMediaRequest] = []
    /// False until the first list for this account has arrived.
    private(set) var hasLoaded = false
    private(set) var error: ErrorState?
    /// The request being cancelled, if any.
    private(set) var cancellingID: String?
    /// Why the last cancel failed.
    private(set) var actionMessage: String?

    @ObservationIgnored private let source: Source
    @ObservationIgnored private var nextCursor: String?
    /// The account and request source the shown list was loaded through.
    @ObservationIgnored private var loadedIdentity: String?
    /// Bumped by every `load()`, so only the latest can change the list.
    @ObservationIgnored private var loadGeneration = 0
    @ObservationIgnored private var isLoadingMore = false
    @ObservationIgnored private var broadcastReload: Task<Void, Never>?

    init(source: Source? = nil) {
        self.source = source ?? .live
    }

    /// Fetches the first page. A list already shown for the same account
    /// stays until the fetch succeeds; another account's is cleared first.
    func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        let identity = source.identity()
        if identity != loadedIdentity {
            requests = []
            nextCursor = nil
            hasLoaded = false
            actionMessage = nil
            loadedIdentity = nil
        }
        error = nil
        do {
            let page = try await source.page(nil)
            guard !Task.isCancelled, generation == loadGeneration, identity == source.identity() else { return }
            requests = page.requests
            nextCursor = page.nextCursor
            loadedIdentity = identity
            hasLoaded = true
        } catch {
            guard !Task.isCancelled, generation == loadGeneration, identity == source.identity(),
                  requests.isEmpty else { return }
            self.error = RequestDetailModel.loadFailureState(for: error)
        }
    }

    /// Fetches the next page as the last shown request appears. A page that
    /// fails is asked for again the next time that request appears.
    func loadMoreIfNeeded(after item: MyMediaRequest) async {
        guard item.id == requests.last?.id, let cursor = nextCursor, !isLoadingMore else { return }
        let generation = loadGeneration
        let identity = source.identity()
        guard identity == loadedIdentity else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await source.page(cursor),
              generation == loadGeneration, identity == source.identity() else { return }
        let shown = Set(requests.map(\.id))
        requests += page.requests.filter { !shown.contains($0.id) }
        nextCursor = page.nextCursor
    }

    /// Cancels a request the list offered to cancel, then tells the other
    /// request screens. Nothing is sent once the account, profile or request
    /// source is no longer the one the list was loaded through.
    func cancel(_ item: MyMediaRequest) async {
        guard item.canCancel, cancellingID == nil else { return }
        let identity = source.identity()
        guard identity == loadedIdentity, requests.contains(where: { $0.id == item.id }) else { return }
        actionMessage = nil
        cancellingID = item.id
        defer { cancellingID = nil }

        let record: MediaRequest
        do {
            record = try await source.cancel(item.request)
        } catch {
            guard identity == source.identity() else { return }
            actionMessage = RequestDetailModel.submitFailureMessage(for: error)
            // Refused or gone: the request changed on the server meanwhile.
            if Self.isRefusal(error) { await load() }
            return
        }
        guard identity == source.identity() else { return }
        if let index = requests.firstIndex(where: { $0.id == item.id }) {
            requests[index] = MyMediaRequest(request: record, canCancel: false)
        }
        source.publish(record)
    }

    /// Silo answers 404 or 409, and Seerr marks its own refusal.
    nonisolated static func isRefusal(_ error: Error) -> Bool {
        if case HTTPError.http(let status, _) = error { return status == 404 || status == 409 }
        return (error as? TVSeerrError)?.refusesCancel == true
    }

    /// Reloads when a request was made or cancelled on another screen.
    func handleBroadcast(_ record: MediaRequest) {
        guard hasLoaded, cancellingID == nil,
              !requests.contains(where: { $0.request == record }) else { return }
        broadcastReload?.cancel()
        broadcastReload = Task { await load() }
    }
}

extension MediaRequest {
    /// This request as a poster card, so My Requests shows the same card as
    /// Search's Available to request.
    var cardResult: RequestMediaResult {
        RequestMediaResult(
            mediaType: mediaType, tmdbId: tmdbId, title: title, year: year, overview: overview,
            posterPath: posterPath, backdropPath: backdropPath, releaseDate: nil, voteAverage: nil,
            availability: status == .completed && outcome == .active ? .available : .missing,
            libraryContentId: libraryContentId,
            request: RequestRecordPatch.state(for: self)
        )
    }
}
