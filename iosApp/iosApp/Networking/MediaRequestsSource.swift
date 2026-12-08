import Foundation

/// Where request search, detail and submit go for the active account.
///
/// A Silo account whose server has requests on, and allows them for this
/// profile, uses Silo's own requests through its existing sign-in. Any
/// other account (Emby, Jellyfin, or Silo with requests off or on a v1-only
/// server) uses its saved Seerr connection, if it has one.
@MainActor
enum MediaRequestsSource {
    enum Backend: Equatable {
        case silo
        case seerr
    }

    static var backend: Backend? {
        if RequestsFeatureStore.shared.isEnabled { return .silo }
        if TVSeerrConnectionStore.shared.isConfigured { return .seerr }
        return nil
    }

    static var isAvailable: Bool { backend != nil }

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
        switch try current() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloRequestsSearch(query, mediaType: mediaType) }
        case .seerr:
            return try await TVSeerrConnectionStore.shared.search(query)
        }
    }

    static func detail(type: RequestMediaType, id: Int) async throws -> RequestMediaDetail {
        switch try current() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloRequestDetail(type: type, tmdbId: id) }
        case .seerr:
            return try await TVSeerrConnectionStore.shared.detail(type: type, id: id)
        }
    }

    static func create(_ input: CreateRequestInput) async throws -> MediaRequest {
        switch try current() {
        case .silo:
            return try await silo { try await VividAPI.shared.siloCreateRequest(input) }
        case .seerr:
            return try await TVSeerrConnectionStore.shared.create(input)
        }
    }

    // MARK: Helpers

    private static func current() throws -> Backend {
        guard let backend else { throw MediaRequestsUnavailable() }
        return backend
    }

    /// Runs a Silo call, dropping the answer if the account, profile or
    /// backend changed meanwhile. Nil means the account stopped being a
    /// Silo v2 account while the call was being set up.
    private static func silo<T>(_ call: () async throws -> T?) async throws -> T {
        let start = identity
        let result = try await call()
        guard start == identity else { throw CancellationError() }
        guard let result else { throw MediaRequestsUnavailable() }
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
