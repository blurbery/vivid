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
        /// True when the source deletes a cancelled request (Seerr) and
        /// false when it keeps it in the list as cancelled (Silo).
        var removesCancelled: @MainActor () -> Bool = { false }

        @MainActor
        static var live: Source {
            Source(
                identity: { MediaRequestsSource.identity },
                page: { try await MediaRequestsSource.myRequests(cursor: $0) },
                cancel: { try await MediaRequestsSource.cancel($0) },
                publish: { RequestsEventBus.shared.publish($0) },
                removesCancelled: { MediaRequestsSource.backend == .seerr }
            )
        }
    }

    /// A request the user has chosen to cancel, with the account, profile
    /// and request source it was chosen under. The cancel is sent only
    /// while that is still the one in use, so a confirmation left open
    /// across a change of connection can't cancel another connection's
    /// request that happens to share the ID.
    struct CancelTarget: Equatable {
        let item: MyMediaRequest
        fileprivate let identity: String
    }

    private(set) var requests: [MyMediaRequest] = []
    /// False until the first list for this account has arrived.
    private(set) var hasLoaded = false
    private(set) var error: ErrorState?
    /// The request being cancelled, if any.
    private(set) var cancellingID: String?
    /// Why the last cancel failed.
    private(set) var actionMessage: String?
    /// Goes up each time a first page replaces the list, so the screen can
    /// ask for the next page when the last card was already showing.
    private(set) var listRevision = 0

    @ObservationIgnored private let source: Source
    @ObservationIgnored private var nextCursor: String?
    /// The account and request source the shown list was loaded through.
    @ObservationIgnored private var loadedIdentity: String?
    /// Bumped by every `load()` and every successful cancel, so a first or
    /// further page asked for before then can't change the list.
    @ObservationIgnored private var loadGeneration = 0
    /// The generation whose further page is on its way. An older
    /// generation's page neither blocks a newer one nor clears its claim.
    @ObservationIgnored private var pagingGeneration: Int?
    /// First and further pages asked for and not yet answered.
    @ObservationIgnored private var pagesInFlight = 0
    /// A cancel on a source that deletes the request moved every later
    /// request up one, so the cursor no longer fits. No further page is
    /// asked for until a fresh first page has arrived.
    @ObservationIgnored private var needsFreshFirstPage = false
    /// The generation whose first page is on its way. A first or further
    /// page from before a cancel belongs to an older generation, so it
    /// doesn't hold up the first-page retry.
    @ObservationIgnored private var firstPageGeneration: Int?
    /// The record this model last published, which its own broadcast
    /// doesn't reload for.
    @ObservationIgnored private var ownBroadcast: MediaRequest?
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
        pagesInFlight += 1
        firstPageGeneration = generation
        defer {
            pagesInFlight -= 1
            if firstPageGeneration == generation { firstPageGeneration = nil }
        }
        do {
            let page = try await source.page(nil)
            guard !Task.isCancelled, generation == loadGeneration, identity == source.identity() else { return }
            requests = page.requests
            nextCursor = page.nextCursor
            loadedIdentity = identity
            hasLoaded = true
            needsFreshFirstPage = false
            listRevision &+= 1
        } catch {
            guard !Task.isCancelled, generation == loadGeneration, identity == source.identity(),
                  requests.isEmpty else { return }
            self.error = RequestDetailModel.loadFailureState(for: error)
        }
    }

    /// Fetches the next page as the last shown request appears. A page that
    /// fails is asked for again the next time that request appears.
    func loadMoreIfNeeded(after item: MyMediaRequest) async {
        if needsFreshFirstPage {
            // The reload after a cancel failed. The last request appearing
            // again asks for the first page once more, never the old cursor.
            if item.id == requests.last?.id, firstPageGeneration != loadGeneration { await load() }
            return
        }
        let generation = loadGeneration
        guard item.id == requests.last?.id, let cursor = nextCursor, pagingGeneration != generation else { return }
        let identity = source.identity()
        guard identity == loadedIdentity else { return }
        pagingGeneration = generation
        pagesInFlight += 1
        defer {
            pagesInFlight -= 1
            if pagingGeneration == generation { pagingGeneration = nil }
        }
        guard let page = try? await source.page(cursor),
              generation == loadGeneration, identity == source.identity() else { return }
        let shown = Set(requests.map(\.id))
        requests += page.requests.filter { !shown.contains($0.id) }
        nextCursor = page.nextCursor
    }

    /// The request to confirm cancelling, tied to the account, profile and
    /// request source in use now. Nil when the shown list isn't theirs or
    /// the request can't be cancelled.
    func cancelTarget(for item: MyMediaRequest) -> CancelTarget? {
        let identity = source.identity()
        guard item.canCancel, identity == loadedIdentity else { return nil }
        return CancelTarget(item: item, identity: identity)
    }

    /// Whether a confirmation opened for `target` may still be shown.
    func isCurrent(_ target: CancelTarget) -> Bool {
        target.identity == source.identity() && target.identity == loadedIdentity
    }

    /// Cancels a request straight away, under the account in use now.
    func cancel(_ item: MyMediaRequest) async {
        guard let target = cancelTarget(for: item) else { return }
        await cancel(target)
    }

    /// Cancels a confirmed request, then tells the other request screens.
    /// Nothing is sent unless the account, profile and request source are
    /// still the ones the request was chosen under and the list still
    /// offers to cancel it.
    func cancel(_ target: CancelTarget) async {
        let item = target.item
        let identity = target.identity
        guard cancellingID == nil, isCurrent(target),
              requests.contains(where: { $0.id == item.id && $0.canCancel }) else { return }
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
        // A page asked for before the cancel still has the request as
        // pending, so it's dropped and asked for again below.
        let droppedPages = pagesInFlight > 0
        loadGeneration &+= 1
        let removes = source.removesCancelled()
        if removes {
            requests.removeAll { $0.id == item.id }
            nextCursor = nil
            needsFreshFirstPage = true
        } else if let index = requests.firstIndex(where: { $0.id == item.id }) {
            requests[index] = MyMediaRequest(request: record, canCancel: false)
        }
        ownBroadcast = record
        source.publish(record)
        // A source that deletes the request has moved every later request
        // up one, so the next page's cursor no longer fits the list.
        if removes || droppedPages { await load() }
    }

    /// Silo answers 404 or 409, and Seerr marks its own refusal.
    nonisolated static func isRefusal(_ error: Error) -> Bool {
        if case HTTPError.http(let status, _) = error { return status == 404 || status == 409 }
        return (error as? TVSeerrError)?.refusesCancel == true
    }

    /// Reloads when a request was made or cancelled on another screen.
    func handleBroadcast(_ record: MediaRequest) {
        guard hasLoaded, cancellingID == nil, record != ownBroadcast,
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
            availability: shownStatus == .completed && outcome == .active ? .available : .missing,
            libraryContentId: libraryContentId,
            request: RequestRecordPatch.state(for: self)
        )
    }
}
