import Foundation

/// What the request page's main button does and shows.
enum RequestPrimaryAction: Equatable {
    case loading
    case submitting
    case status(RequestBadge)
    case request
}

/// What a title's request page offers. A series page's Request More Seasons
/// asks the same questions, so the two can't disagree.
extension RequestMediaDetail {
    /// The seasons that can still be asked for.
    var requestableSeasons: Set<Int> {
        mediaType == .series ? Set((seasons ?? []).filter(\.isRequestable).map(\.seasonNumber)) : []
    }

    /// What the page's button shows, or nil while the title can be
    /// requested. Silo calls a series available once the library has any of
    /// it, and still takes a request for the seasons it lacks. An open
    /// request shows its status until the library has the seasons it covers.
    var requestBadge: RequestBadge? {
        if request.requestable, !requestableSeasons.isEmpty { return nil }
        if availability == .available, let status = request.shownStatus, lacksRequestedSeason {
            return RequestBadge.forRecord(status: status, outcome: .active, reason: request.reason)
        }
        return RequestBadge.forCard(availability: availability, request: request)
    }

    private var lacksRequestedSeason: Bool {
        (seasons ?? []).contains { $0.requested && $0.availability != .available }
    }

    /// Whether the page looks for the title in the library, to offer Open in
    /// Library. A request Silo still calls open doesn't rule that out: the
    /// title, or part of a series, can be there already.
    var mayBeInLibrary: Bool {
        guard let requestBadge else { return false }
        return requestBadge == .inLibrary || request.status == .completed
            || (availability == .available && !lacksRequestedSeason)
    }

    /// The page would let the viewer ask for at least one season.
    var offersMoreSeasons: Bool { requestBadge == nil && !requestableSeasons.isEmpty }

    /// The seasons a request for `selected` names. Nil, the whole series,
    /// when there's nothing to choose from or every choice is still on, so
    /// the server decides which seasons that means as it always has. A
    /// series with a season already asked for always names the ones it
    /// wants, so the rest of a partly requested series is never sent as the
    /// whole. So does one Silo has part of: for the whole series it only
    /// looks for aired seasons, and refuses when just later ones are missing.
    func seasonsToName(selected: Set<Int>) -> [Int]? {
        let requestable = requestableSeasons
        guard !requestable.isEmpty else { return nil }
        if selected == requestable, availability != .available,
           !(seasons ?? []).contains(where: \.requested) { return nil }
        return selected.intersection(requestable).sorted()
    }

    /// This title once `record` was accepted for `named` seasons, or for
    /// every requestable one when nil. Those seasons can't be asked for
    /// again until the source sends fresh detail.
    func accepting(_ record: MediaRequest, naming named: [Int]?) -> RequestMediaDetail {
        let asked = named.map { Set($0) } ?? requestableSeasons
        var title = self
        title.request = RequestRecordPatch.state(for: record)
        title.seasons = seasons?.map { season in
            guard asked.contains(season.seasonNumber) else { return season }
            var season = season
            season.requested = true
            season.requestable = false
            season.requestApproved = record.status != .pending
            return season
        }
        // Seerr, which rules on each season itself, takes another request
        // for the seasons left, as its fresh detail would say.
        if title.seasons?.contains(where: { $0.requestable == true }) == true { title.request = request }
        return title
    }
}

/// Loads one title for its request page, from Silo's own requests or Seerr
/// (see `MediaRequestsSource`), and submits a request for it.
@MainActor
@Observable
final class RequestDetailModel {
    /// Where the title comes from and its request goes. Tests replace it.
    struct Source {
        var identity: @MainActor () -> String
        var detail: @MainActor (RequestMediaType, Int) async throws -> RequestMediaDetail
        var create: @MainActor (CreateRequestInput) async throws -> MediaRequest
        var publish: @MainActor (MediaRequest) -> Void
        /// Tells the series' page what this one just loaded.
        var keepAnswer: @MainActor (RequestMediaDetail, Int) -> Void
        var logo: @MainActor (_ media: String, _ id: Int) async throws -> URL?

        @MainActor
        static var live: Source {
            Source(
                identity: { MediaRequestsSource.identity },
                detail: { try await MediaRequestsSource.detail(type: $0, id: $1) },
                create: { try await MediaRequestsSource.create($0) },
                publish: { RequestsEventBus.shared.publish($0) },
                keepAnswer: { MoreSeasonsLookup.shared.keep($0, tmdbId: $1) },
                logo: { try await TVTMDbStore.shared.titleLogoURL(media: $0, id: $1) }
            )
        }
    }

    let mediaType: RequestMediaType
    let tmdbId: Int

    private(set) var detail: RequestMediaDetail?
    private(set) var error: ErrorState?
    private(set) var isSubmitting = false
    private(set) var actionMessage: String?
    /// The title's logo from TMDb, when it has one and the lookup worked.
    /// The page spells the title out until then, and if not.
    private(set) var logoURL: URL?
    @ObservationIgnored private var logoLookup: Task<Void, Never>?
    /// The seasons of a series that will be requested. Every season that
    /// can be requested starts chosen.
    private(set) var selectedSeasons: Set<Int> = []
    #if os(tvOS)
    /// Seasons were left out of a request just accepted. The button keeps
    /// focus, so none is chosen for a second press to send.
    private var leftSeasonsOut = false
    #endif

    /// The request backend and account the shown detail was loaded through.
    @ObservationIgnored private var loadedIdentity: String?
    /// Requests accepted from this page. A reload asked for before one is
    /// out of date when it arrives.
    @ObservationIgnored private var acceptedCount = 0
    @ObservationIgnored private var broadcastReload: Task<Void, Never>?
    /// When the page was opened.
    @ObservationIgnored private let opened: Date
    @ObservationIgnored private let source: Source

    init(mediaType: RequestMediaType, tmdbId: Int, source: Source? = nil) {
        self.source = source ?? .live
        self.mediaType = mediaType
        self.tmdbId = tmdbId
        opened = Date()
    }

    var primaryAction: RequestPrimaryAction {
        guard let detail else { return .loading }
        if isSubmitting { return .submitting }
        if let badge = detail.requestBadge {
            return .status(badge)
        }
        return .request
    }

    /// A series' seasons, when its source lists more than one. Shown to
    /// choose from while the series can be requested.
    var seasons: [RequestMediaSeason] {
        guard mediaType == .series, let seasons = detail?.seasons, seasons.count > 1 else { return [] }
        return seasons
    }

    /// Every season the source lists, a single one included. What can be
    /// asked for is worked out from these; `seasons` only decides whether
    /// there's a choice to show.
    private var listedSeasons: [RequestMediaSeason] {
        mediaType == .series ? detail?.seasons ?? [] : []
    }

    private var requestableSeasons: Set<Int> { detail?.requestableSeasons ?? [] }

    /// False when seasons are offered and none is chosen, and when the
    /// source rules every listed season out, as Seerr does for a series it
    /// has part of each season of: a request would then ask for nothing.
    var hasSeasonsToRequest: Bool {
        if requestableSeasons.isEmpty { return !listedSeasons.contains { $0.requestable == false } }
        return !selectedSeasons.isEmpty
    }

    func toggleSeason(_ number: Int) {
        guard primaryAction == .request, requestableSeasons.contains(number) else { return }
        if selectedSeasons.contains(number) {
            selectedSeasons.remove(number)
        } else {
            selectedSeasons.insert(number)
        }
    }

    /// Fetches the title. A detail already shown stays until a fetch succeeds.
    func load() async {
        error = nil
        let identity = source.identity()
        let accepted = acceptedCount
        do {
            let loaded = try await source.detail(mediaType, tmdbId)
            guard !Task.isCancelled, accepted == acceptedCount else { return }
            let before = requestableSeasons
            detail = loaded
            // Going back to the series' page finds the same answer in More.
            if mediaType == .series { source.keepAnswer(loaded, tmdbId) }
            if logoURL == nil, logoLookup == nil {
                let media = mediaType == .series ? "tv" : "movie"
                let id = tmdbId
                let logo = source.logo
                logoLookup = Task { [weak self] in
                    do {
                        let url = try await logo(media, id)
                        guard !Task.isCancelled else { return }
                        self?.logoURL = url
                    } catch {
                        // A lookup that failed is tried again on the next
                        // load; one TMDb answered with no logo is not.
                        self?.logoLookup = nil
                    }
                }
            }
            loadedIdentity = identity
            // A choice already made is kept unless the seasons on offer
            // changed. With none chosen, they're all chosen again.
            #if os(tvOS)
            let choosesAll = !leftSeasonsOut
            #else
            let choosesAll = true
            #endif
            if choosesAll, requestableSeasons != before || selectedSeasons.isEmpty {
                selectedSeasons = requestableSeasons
            } else {
                selectedSeasons.formIntersection(requestableSeasons)
            }
        } catch {
            guard !Task.isCancelled, detail == nil else { return }
            self.error = Self.loadFailureState(for: error)
        }
    }

    private var matchedID: String?

    var mayBeInLibrary: Bool { !isSubmitting && detail?.mayBeInLibrary == true }

    var libraryID: String? {
        guard mayBeInLibrary, loadedIdentity == MediaRequestsSource.identity else { return nil }
        return matchedID
    }

    func findLibraryTitle() async {
        guard mayBeInLibrary, let detail, tmdbId > 0,
              loadedIdentity == MediaRequestsSource.identity else {
            matchedID = nil
            return
        }
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth(),
              loadedIdentity == MediaRequestsSource.identity else {
            matchedID = nil
            return
        }
        let indexed = await StudiosNetworksStore.shared.libraryContentId(
            tmdbId: tmdbId, media: mediaType == .movie ? .movie : .series
        )
        let found = await RequestLibraryLookup.find(
            preferred: [indexed, detail.libraryContentId].compactMap { $0 },
            search: {
                try await RequestLibraryLookup.search(title: detail.title, type: self.mediaType, offset: 0, auth: auth).ids
            },
            matches: { id in
                let item = try await VividAPI.shared.itemDetail(contentId: id, expectedAuth: auth)
                return RequestLibraryLookup.matches(item, id: id, type: self.mediaType, tmdbId: self.tmdbId)
            }
        )
        guard await TokenStore.shared.currentOrdinaryRequestAuth(matchingIdentityOf: auth) != nil,
              !Task.isCancelled, loadedIdentity == MediaRequestsSource.identity else { return }
        matchedID = found
    }

    func retry() {
        Task { await load() }
    }

    /// Reloads when another screen's request was for this title.
    func handleBroadcast(_ record: MediaRequest) {
        guard let detail, !isSubmitting,
              record.mediaType == detail.mediaType, record.tmdbId == detail.tmdbId else { return }
        broadcastReload?.cancel()
        broadcastReload = Task { await load() }
    }

    /// A press this soon after the page opens is taken as the tail of the
    /// one that opened it, a double tap or a second Select, and sends
    /// nothing: the button stands where that press lands, and has focus as
    /// the page opens on Apple TV. Counted from the page opening, not from
    /// the title loading, so a slow load doesn't swallow a real press.
    private static let settleTime: TimeInterval = 1

    func requestTapped() {
        guard primaryAction == .request, hasSeasonsToRequest else { return }
        guard Date().timeIntervalSince(opened) >= Self.settleTime else { return }
        Task { await submit() }
    }

    func submit() async {
        guard primaryAction == .request, hasSeasonsToRequest, let detail else { return }
        isSubmitting = true
        actionMessage = nil
        defer { isSubmitting = false }

        guard source.identity() == loadedIdentity else {
            actionMessage = Self.connectionChangedMessage
            return
        }
        let named = detail.seasonsToName(selected: selectedSeasons)
        let input = CreateRequestInput(
            mediaType: detail.mediaType,
            tmdbId: detail.tmdbId,
            tvdbId: detail.tvdbId,
            imdbId: detail.imdbId,
            title: detail.title,
            year: detail.year,
            overview: detail.overview,
            posterPath: detail.posterPath,
            backdropPath: detail.backdropPath,
            seasons: named
        )
        let record: MediaRequest
        do {
            record = try await source.create(input)
        } catch {
            actionMessage = Self.submitFailureMessage(for: error)
            // A conflict (already requested or in the library, or requests
            // turned off) or a used-up quota means the shown state is stale.
            if case HTTPError.http(let status, _) = error, status == 409 || status == 429 { await load() }
            return
        }
        // Shown straight away, so a reload that fails never leaves the button
        // ready to send the same request again.
        acceptedCount += 1
        self.detail = detail.accepting(record, naming: named)
        #if os(tvOS)
        leftSeasonsOut = !requestableSeasons.isEmpty
        selectedSeasons = []
        #else
        selectedSeasons = requestableSeasons
        #endif
        source.publish(record)
        await load()
    }

    static var connectionChangedMessage: String {
        String(localized: "This account's connection changed. Open the title again from Search.")
    }

    /// A fetch that fails because the account or its request connection
    /// changed mid-call reads as a connection change, never as the system's
    /// cancellation text.
    static func loadFailureState(for error: Error) -> ErrorState {
        if isCancellation(error) {
            return ErrorState(TVSeerrError(message: connectionChangedMessage))
        }
        return ErrorState(error)
    }

    /// A submit is never cancelled itself, so a cancellation means the
    /// connection changed while it was sending.
    static func submitFailureMessage(for error: Error) -> String {
        if isCancellation(error) { return connectionChangedMessage }
        return error.localizedDescription
    }

    private static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        if case HTTPError.requestIdentityChanged = error { return true }
        if case HTTPError.network(let underlying) = error, isCancellation(underlying) { return true }
        return false
    }
}

/// Request pages and availability alerts must agree on the title's identity.
@MainActor
enum RequestLibraryLookup {
    static func find(
        preferred: [String], search: @MainActor () async throws -> [String],
        matches: @MainActor (String) async throws -> Bool
    ) async -> String? {
        var seen = Set<String>()
        @MainActor func firstMatch(_ ids: [String]) async -> String? {
            for id in ids where safeID(id) && seen.insert(id).inserted {
                guard !Task.isCancelled else { return nil }
                if (try? await matches(id)) == true { return id }
            }
            return nil
        }
        if let id = await firstMatch(preferred) { return id }
        guard !Task.isCancelled, let ids = try? await search() else { return nil }
        return await firstMatch(ids)
    }

    static func search(
        title: String, type: RequestMediaType, offset: Int, auth: CapturedOrdinaryRequestAuth
    ) async throws -> (ids: [String], more: Bool) {
        let page = try await VividAPI.shared.catalog(query: [
            "source": "query", "q": title, "type": type.rawValue,
            "limit": "8", "offset": String(offset)
        ], as: CatalogResponse.self, expectedAuth: auth)
        let end = offset + page.items.count
        let more = page.hasMore ?? page.total.map { end < $0 } ?? (page.items.count == 8)
        return (page.items.map(\.contentId), more && !page.items.isEmpty)
    }

    static func matches(_ detail: ItemDetail, id: String, type: RequestMediaType, tmdbId: Int) -> Bool {
        detail.contentId == id && detail.type.lowercased() == type.rawValue && detail.tmdbId == String(tmdbId)
    }

    static func safeID(_ id: String) -> Bool {
        !id.isEmpty && id != "." && id != ".." && id.utf8.count <= 256
            && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_:.".contains($0)) }
    }
}
