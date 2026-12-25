import Foundation

// Media request models, shared by Silo's own requests (`/api/v2/requests`)
// and the Seerr connection, including My Requests. This file must compile on its own with Foundation
// (`scripts/ci/check-seerr-client.sh` builds it next to the Seerr client).

/// A string enum that reads any value it doesn't know as `unknown`, so a
/// newer server can't fail a whole reply by adding a case.
protocol RequestWireEnum: RawRepresentable, Decodable where RawValue == String {
    static var unknown: Self { get }
}

extension RequestWireEnum {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .unknown
    }
}

// MARK: - Wire enums

/// Movies and series only. `.all` is just a search filter value; results
/// never carry it.
enum RequestMediaType: String, Codable, Hashable, CaseIterable, Identifiable, RequestWireEnum {
    case movie
    case series
    case all
    case unknown

    var id: Self { self }

    var displayName: String {
        switch self {
        case .movie: String(localized: "Movie")
        case .series: String(localized: "series.typeLabel", defaultValue: "Series", comment: "Media type label for a single series")
        case .all: String(localized: "All")
        case .unknown: String(localized: "Title")
        }
    }
}

/// Where a request (or one of its targets) is up to. Only targets use
/// `failed`; a request shows failure through its `outcome`.
enum RequestStatus: String, Codable, Hashable, RequestWireEnum {
    case pending
    case approved
    case queued
    case downloading
    case completed
    case failed
    case unknown
}

/// Whether a request is still active. A declined or cancelled request keeps
/// its last status and changes only this.
enum RequestOutcome: String, Codable, Hashable, RequestWireEnum {
    case active
    case declined
    case cancelled
    case failed
    case unknown
}

/// A Silo v2 request's `state`, which unlike its status says whether the
/// library has what was asked for. The values that repeat a final outcome
/// read as `unknown`. Older servers and Seerr send none.
enum RequestLibraryState: String, Codable, Hashable, RequestWireEnum {
    case pending
    case approved
    case processing
    /// Some of the requested seasons' episodes are in, not all.
    case partiallyAvailable = "partially_available"
    case available
    case unknown

    /// The status to show for a request. Silo calls one completed once its
    /// downloads finish, which can be before the library has the title or all
    /// of its seasons. Until then it's still on its way.
    static func shownStatus(_ status: RequestStatus, state: Self?) -> RequestStatus {
        switch state {
        case .available: .completed
        case .pending, .approved, .processing, .partiallyAvailable: status == .completed ? .downloading : status
        case .unknown, nil: status
        }
    }
}

enum RequestAvailability: String, Codable, Hashable, RequestWireEnum {
    case missing
    case available
    case unknown
}

// MARK: - Feature status

/// `GET /api/v2/requests/status`, for the signed-in account and profile.
struct SiloRequestsStatus: Decodable {
    let requestsEnabled: Bool
    /// False when this account or profile may not request, for example a
    /// blocked user.
    let allowed: Bool
    /// `available`, `disabled`, `not_configured` or `unsupported`.
    let state: String

    /// Requests are on, set up on the server and allowed for this viewer.
    var isUsable: Bool { requestsEnabled && allowed && state == "available" }
}

// MARK: - Results

/// The signed-in user's request state for one title, worked out by the
/// server, so the app never reasons about duplicates or quotas itself.
struct RequestState: Codable, Hashable {
    let status: RequestStatus?
    let requestable: Bool
    /// The server's reason token (`already_requested`, `quota_exceeded` and
    /// so on) when the title can't be requested. Shown through
    /// `RequestErrorCopy`, never as is.
    let reason: String?
    let requestId: String?
    /// The open request's own state, from Silo v2.
    var state: RequestLibraryState? = nil

    var shownStatus: RequestStatus? { status.map { RequestLibraryState.shownStatus($0, state: state) } }
}

/// One search result with its availability on this server and request state.
struct RequestMediaResult: Codable, Identifiable, Hashable {
    let mediaType: RequestMediaType
    let tmdbId: Int
    let title: String
    let year: Int?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let voteAverage: Double?
    let availability: RequestAvailability
    let libraryContentId: String?
    let request: RequestState

    var id: String { "\(mediaType.rawValue):\(tmdbId)" }
}

struct RequestMediaPage: Codable {
    let page: Int
    let totalPages: Int
    let totalResults: Int
    let results: [RequestMediaResult]
}

// MARK: - Detail

/// How much of a season the library has.
enum RequestSeasonAvailability: String, Codable, Hashable, RequestWireEnum {
    case missing
    case partial
    case available
    case unknown
}

/// One regular season of a requestable series.
struct RequestMediaSeason: Codable, Hashable, Identifiable {
    let seasonNumber: Int
    let name: String?
    let episodeCount: Int?
    let airDate: String?
    let availability: RequestSeasonAvailability
    /// The title's active request already covers this season.
    var requested: Bool
    /// Set when the source has its own rule for what can be asked for:
    /// Seerr drops a season it has in part from a request. Nil uses the
    /// usual rule.
    var requestable: Bool? = nil
    /// True when the request covering this season has been approved. Only
    /// Seerr says; nil reads as pending.
    var requestApproved: Bool? = nil

    var id: Int { seasonNumber }
    /// A season the library has whole, or one already asked for, can't be
    /// requested again.
    var isRequestable: Bool { requestable ?? (availability != .available && !requested) }
}

/// One billed actor on a requestable title.
struct RequestCastMember: Codable, Hashable {
    let name: String
    let character: String?
    /// A raw TMDb image path.
    let profilePath: String?
    let order: Int?
}

/// Everything shown on a requestable title's page, with the same
/// availability and request state as a result.
struct RequestMediaDetail: Codable {
    let mediaType: RequestMediaType
    let tmdbId: Int
    let imdbId: String?
    let tvdbId: Int?
    let title: String
    let tagline: String?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let releaseDate: String?
    let year: Int?
    let runtime: Int?
    let genres: [String]?
    let voteAverage: Double?
    let voteCount: Int?
    let contentRating: String?
    let numberOfSeasons: Int?
    let numberOfEpisodes: Int?
    let networks: [String]?
    /// The billed cast, in billing order.
    let cast: [RequestCastMember]?
    let director: String?
    /// Writing credits. Seerr sends them; Silo's own requests don't.
    let writers: [String]?
    let creators: [String]?
    let recommendations: [RequestMediaResult]?
    let availability: RequestAvailability
    let libraryContentId: String?
    var request: RequestState
    /// A series' regular seasons, specials left out. Nil or empty when the
    /// source doesn't list them.
    var seasons: [RequestMediaSeason]?
}

// MARK: - Requests

/// One request sent to one integration at one quality.
struct RequestTarget: Codable, Hashable {
    let quality: String?
    let status: RequestStatus
    let lastError: String?
}

/// A request the user has made.
struct MediaRequest: Codable, Identifiable, Hashable {
    let id: String
    let mediaType: RequestMediaType
    let tmdbId: Int
    let title: String
    let year: Int?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    let status: RequestStatus
    let outcome: RequestOutcome
    var state: RequestLibraryState? = nil
    let targets: [RequestTarget]?
    let libraryContentId: String?
    let lastError: String?
    let createdAt: Date
    let updatedAt: Date
    let completedAt: Date?
    /// The regular seasons covered by a series request, when the source supplies them.
    var seasons: [Int]? = nil
    /// The Silo profile that asked, since Silo lists the whole account's
    /// requests. Empty in My Requests when Silo recorded none. Seerr's list is
    /// one user's and doesn't say, so it's nil.
    var requestedByProfileId: String? = nil
}

/// What the app sends to create a request.
struct CreateRequestInput: Encodable {
    let mediaType: RequestMediaType
    let tmdbId: Int
    let tvdbId: Int?
    let imdbId: String?
    let title: String
    let year: Int?
    let overview: String?
    let posterPath: String?
    let backdropPath: String?
    /// A series' season numbers to request. Nil asks for the whole series:
    /// on Silo, every aired season the library doesn't have whole.
    var seasons: [Int]? = nil
}

// MARK: - My Requests

/// What the app sends to cancel a request on Silo. An empty object when no
/// reason is given.
struct CancelRequestInput: Encodable {
    let reason: String?
}

/// One page of `GET /api/v2/requests/mine`, newest first.
struct SiloMyRequestsPage: Decodable {
    struct PageInfo: Decodable {
        let hasMore: Bool
        let nextCursor: String?
    }

    let items: [MediaRequest]
    /// Absent when the server sent everything at once.
    let page: PageInfo?

    /// Every request here belongs to the signed-in account, so each can be
    /// cancelled while Silo still allows it.
    var myRequests: MyMediaRequestsPage {
        MyMediaRequestsPage(
            requests: items.map { item in
                var request = item
                request.requestedByProfileId = item.requestedByProfileId ?? ""
                return MyMediaRequest(
                    request: request,
                    canCancel: MyMediaRequest.canCancel(status: request.status, outcome: request.outcome, isOwn: true),
                    isOwn: true
                )
            },
            nextCursor: page?.hasMore == true ? page?.nextCursor : nil
        )
    }
}

/// One of the signed-in user's requests, from Silo or Seerr, with whether
/// My Requests offers to cancel it.
struct MyMediaRequest: Identifiable, Hashable {
    let request: MediaRequest
    let canCancel: Bool
    /// Ownership is independent of whether approval still allows cancellation.
    var isOwn: Bool = false
    var hasTitle: Bool = true
    var requires4K: Bool = false

    var id: String { request.id }

    /// Cancel is offered only for the user's own request that is still
    /// waiting for approval. Silo and Seerr both refuse a requester's cancel
    /// once a request has been sent on, and Seerr refuses it once approved.
    static func canCancel(status: RequestStatus, outcome: RequestOutcome, isOwn: Bool) -> Bool {
        isOwn && outcome == .active && status == .pending
    }
}

/// A page of My Requests. `nextCursor` is nil on the last page; it belongs
/// to the request source that made it and is never shown.
struct MyMediaRequestsPage {
    let requests: [MyMediaRequest]
    let nextCursor: String?
}

extension MediaRequest {
    var shownStatus: RequestStatus { RequestLibraryState.shownStatus(status, state: state) }

    /// This request as cancelled just now, for a source (Seerr) that deletes
    /// a cancelled request instead of returning it.
    func cancelled(at date: Date = Date()) -> MediaRequest {
        MediaRequest(
            id: id, mediaType: mediaType, tmdbId: tmdbId, title: title, year: year, overview: overview,
            posterPath: posterPath, backdropPath: backdropPath, status: status, outcome: .cancelled,
            targets: targets, libraryContentId: libraryContentId, lastError: lastError,
            createdAt: createdAt, updatedAt: date, completedAt: completedAt, seasons: seasons,
            requestedByProfileId: requestedByProfileId
        )
    }
}

/// The status My Requests names for a request. A terminal outcome wins over
/// the status, and every in-progress status counts as approved.
enum MyRequestStatus: Equatable {
    case pending
    case approved
    case available
    case declined
    case cancelled
    case failed

    init(status: RequestStatus, outcome: RequestOutcome) {
        switch outcome {
        case .declined: self = .declined
        case .cancelled: self = .cancelled
        case .failed: self = .failed
        case .active, .unknown:
            switch status {
            case .pending: self = .pending
            case .approved, .queued, .downloading, .unknown: self = .approved
            case .completed: self = .available
            case .failed: self = .failed
            }
        }
    }

    var label: String {
        switch self {
        case .pending: String(localized: "Pending")
        case .approved: String(localized: "Approved")
        case .available: String(localized: "Available")
        case .declined: String(localized: "Declined")
        case .cancelled: String(localized: "request.status.cancelled", defaultValue: "Cancelled", comment: "Status of a media request the person withdrew, on My Requests")
        case .failed: String(localized: "Failed")
        }
    }
}
