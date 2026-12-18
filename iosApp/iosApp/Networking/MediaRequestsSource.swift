import Foundation

/// Where request search, detail, submit, My Requests and cancel go for the
/// active account.
///
/// A Silo account whose server has requests on, and allows them for this
/// profile, uses Silo's own requests through its existing sign-in. A Silo
/// account gets nothing while its status check is still running or when
/// Silo refuses the profile, so a request doesn't go to Seerr when Silo
/// should have it. Any other account (Emby, Jellyfin, or Silo with requests
/// off, on a v1-only server, or whose check failed) uses its saved Seerr
/// connection, if it has one.
@MainActor
enum MediaRequestsSource {
    enum Backend: Equatable {
        case silo
        case seerr
    }

    static var backend: Backend? {
        backend(
            for: RequestsFeatureStore.shared.availability,
            isSilo: MediaServerProvider.forServerID(ServerRegistry.shared.activeServerId) == .silo,
            hasSeerr: TVSeerrConnectionStore.shared.isConfigured
        )
    }

    /// The choice itself, from Silo's answer, the account's provider and
    /// whether it has a Seerr connection.
    nonisolated static func backend(
        for availability: RequestsFeatureStore.Availability, isSilo: Bool, hasSeerr: Bool
    ) -> Backend? {
        switch availability {
        case .usable: return .silo
        case .denied: return nil
        case .unknown where isSilo: return nil
        case .unknown, .unavailable, .failed: return hasSeerr ? .seerr : nil
        }
    }

    static var isAvailable: Bool { backend != nil }

    /// True while a Silo account's status check hasn't answered yet, so
    /// whether it has a request service isn't known.
    static var isPending: Bool {
        RequestsFeatureStore.shared.availability == .unknown
            && MediaServerProvider.forServerID(ServerRegistry.shared.activeServerId) == .silo
    }

    /// Changes whenever the backend, account, profile or Seerr connection
    /// does, so screens can start again and late answers can be dropped.
    static var identity: String {
        switch backend {
        case .silo: "silo:" + RequestsFeatureStore.shared.identity
        case .seerr: "seerr:" + TVSeerrConnectionStore.shared.identity
        case nil: "none"
        }
    }

    static func search(_ query: String, mediaType: RequestMediaType) async throws -> RequestMediaPage {
        switch try activeBackend() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloRequestsSearch(query, mediaType: mediaType) }
        case .seerr:
            return try await current { try await TVSeerrConnectionStore.shared.search(query) }
        }
    }

    static func detail(type: RequestMediaType, id: Int) async throws -> RequestMediaDetail {
        switch try activeBackend() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloRequestDetail(type: type, tmdbId: id) }
        case .seerr:
            return try await current { try await TVSeerrConnectionStore.shared.detail(type: type, id: id) }
        }
    }

    static func create(_ input: CreateRequestInput) async throws -> MediaRequest {
        switch try activeBackend() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloCreateRequest(input) }
        case .seerr:
            return try await current { try await TVSeerrConnectionStore.shared.create(input) }
        }
    }

    /// One page of the signed-in user's requests, newest first. `cursor` is
    /// the last page's `nextCursor`, from the same source.
    static func myRequests(cursor: String? = nil) async throws -> MyMediaRequestsPage {
        switch try activeBackend() {
        case .silo:
            let page: SiloMyRequestsPage = try await silo { try await VividAPI.shared.siloMyRequests(cursor: cursor) }
            return page.myRequests
        case .seerr:
            let skip = cursor.flatMap { Int($0) } ?? 0
            return try await current { try await TVSeerrConnectionStore.shared.myRequests(skip: skip) }
        }
    }

    /// Cancels one of the user's own requests and returns it as cancelled.
    /// Silo keeps the request and marks it; Seerr deletes it.
    static func cancel(_ request: MediaRequest) async throws -> MediaRequest {
        switch try activeBackend() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloCancelRequest(id: request.id) }
        case .seerr:
            try await current { try await TVSeerrConnectionStore.shared.cancel(requestID: request.id) }
            return request.cancelled()
        }
    }

    // MARK: Helpers

    private static func activeBackend() throws -> Backend {
        guard let backend else { throw MediaRequestsUnavailable() }
        return backend
    }

    /// Runs a Silo call through `current`. Nil means the account stopped
    /// being a Silo v2 account while the call was being set up.
    private static func silo<T>(_ call: () async throws -> T?) async throws -> T {
        guard let result = try await current(call) else { throw MediaRequestsUnavailable() }
        return result
    }

    /// Drops the answer if the account, profile or request source changed
    /// while the call ran, so a late reply from one source can't show or be
    /// published once another has taken over. A request the old source has
    /// already accepted stays made.
    private static func current<T>(_ call: () async throws -> T) async throws -> T {
        let start = identity
        let result = try await call()
        guard start == identity else { throw CancellationError() }
        return result
    }
}

/// No request service is set up for the active account. A Silo account may
/// have had requests turned off on the server; any other account needs Seerr.
struct MediaRequestsUnavailable: LocalizedError {
    let isSilo: Bool

    @MainActor
    init() {
        isSilo = MediaServerProvider.forServerID(ServerRegistry.shared.activeServerId) == .silo
    }

    var errorDescription: String? {
        isSilo
            ? String(localized: "Requests aren't available for this account.")
            : String(localized: "Configure Seerr in Settings to request titles.")
    }
}
