import Foundation

/// What the request page's main button does and shows.
enum RequestPrimaryAction: Equatable {
    case loading
    case submitting
    case status(RequestBadge)
    case request
}

/// Loads one title for its request page, from Silo's own requests or Seerr
/// (see `MediaRequestsSource`), and submits a request for it.
@MainActor
@Observable
final class RequestDetailModel {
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

    /// The request backend and account the shown detail was loaded through.
    @ObservationIgnored private var loadedIdentity: String?
    @ObservationIgnored private var broadcastReload: Task<Void, Never>?
    /// When the title first loaded.
    @ObservationIgnored private var firstShown: Date?

    init(mediaType: RequestMediaType, tmdbId: Int) {
        self.mediaType = mediaType
        self.tmdbId = tmdbId
    }

    var primaryAction: RequestPrimaryAction {
        guard let detail else { return .loading }
        if isSubmitting { return .submitting }
        if let badge = RequestBadge.forCard(availability: detail.availability, request: detail.request) {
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

    private var requestableSeasons: Set<Int> {
        Set(seasons.filter(\.isRequestable).map(\.seasonNumber))
    }

    /// False when seasons are offered and none is chosen.
    var hasSeasonsToRequest: Bool {
        requestableSeasons.isEmpty || !selectedSeasons.isEmpty
    }

    func toggleSeason(_ number: Int) {
        guard primaryAction == .request, requestableSeasons.contains(number) else { return }
        if selectedSeasons.contains(number) {
            selectedSeasons.remove(number)
        } else {
            selectedSeasons.insert(number)
        }
    }

    /// The seasons to name in the request. Nil, the whole series, when
    /// there's nothing to choose from or every choice is still on, so the
    /// server decides which seasons that means as it always has.
    private var seasonsToRequest: [Int]? {
        let requestable = requestableSeasons
        guard !requestable.isEmpty, selectedSeasons != requestable else { return nil }
        return selectedSeasons.intersection(requestable).sorted()
    }

    /// Fetches the title. A detail already shown stays until a fetch succeeds.
    func load() async {
        error = nil
        let identity = MediaRequestsSource.identity
        do {
            let loaded = try await MediaRequestsSource.detail(type: mediaType, id: tmdbId)
            guard !Task.isCancelled else { return }
            let before = requestableSeasons
            if firstShown == nil { firstShown = Date() }
            detail = loaded
            if logoURL == nil, logoLookup == nil {
                let media = mediaType == .series ? "tv" : "movie"
                let id = tmdbId
                logoLookup = Task { [weak self] in
                    let url = try? await TVTMDbStore.shared.titleLogoURL(media: media, id: id)
                    guard let url, !Task.isCancelled else { return }
                    self?.logoURL = url
                }
            }
            loadedIdentity = identity
            // A choice already made is kept unless the seasons on offer
            // changed.
            if requestableSeasons != before || selectedSeasons.isEmpty {
                selectedSeasons = requestableSeasons
            }
        } catch {
            guard !Task.isCancelled, detail == nil else { return }
            self.error = Self.loadFailureState(for: error)
        }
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

    /// A press this soon after the title first shows is taken as the tail
    /// of the one that opened the page, a double tap or a second Select,
    /// and sends nothing: the button stands where that press lands, and
    /// has focus as the page opens on Apple TV.
    private static let settleTime: TimeInterval = 1

    func requestTapped() {
        guard primaryAction == .request, hasSeasonsToRequest else { return }
        guard let firstShown, Date().timeIntervalSince(firstShown) >= Self.settleTime else { return }
        Task { await submit() }
    }

    func submit() async {
        guard primaryAction == .request, let detail else { return }
        isSubmitting = true
        actionMessage = nil
        defer { isSubmitting = false }

        guard MediaRequestsSource.identity == loadedIdentity else {
            actionMessage = Self.connectionChangedMessage
            return
        }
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
            seasons: seasonsToRequest
        )
        let record: MediaRequest
        do {
            record = try await MediaRequestsSource.create(input)
        } catch {
            actionMessage = Self.submitFailureMessage(for: error)
            // A conflict (already requested or in the library, or requests
            // turned off) or a used-up quota means the shown state is stale.
            if case HTTPError.http(let status, _) = error, status == 409 || status == 429 { await load() }
            return
        }
        RequestsEventBus.shared.publish(record)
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

/// The facts line under a request page's title.
enum RequestMetaLine {
    static func text(for detail: RequestMediaDetail) -> String {
        var parts: [String] = []
        if let year = detail.year, year > 0 {
            parts.append(String(year))
        }
        if let genres = detail.genres, !genres.isEmpty {
            parts.append(genres.prefix(3).joined(separator: ", "))
        }
        if detail.mediaType == .series {
            if let seasons = detail.numberOfSeasons, seasons > 0 {
                parts.append(String(localized: "\(seasons) seasons"))
            }
        } else if let runtime = detail.runtime, runtime > 0 {
            parts.append(String(localized: "\(runtime) min", comment: "Runtime in minutes"))
        }
        if let creators = detail.creators, !creators.isEmpty {
            parts.append(creators.prefix(2).joined(separator: ", "))
        }
        if let rating = detail.voteAverage, rating > 0 {
            parts.append("TMDB " + rating.formatted(.number.precision(.fractionLength(1))))
        }
        return parts.joined(separator: " · ")
    }
}
