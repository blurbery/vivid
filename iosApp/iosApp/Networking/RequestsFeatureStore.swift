import Foundation

/// What the active Silo account and profile's server says about its own
/// media requests. `AuthService` and `ServerRegistry` reset it on sign-out
/// and profile or server switches, and the app root checks it again at
/// session start and on each foreground.
@MainActor
@Observable
final class RequestsFeatureStore {
    static let shared = RequestsFeatureStore()

    enum Availability: Equatable {
        /// Not asked yet since the last reset, or the check is still running.
        case unknown
        /// The first check since the last reset failed (offline, a timeout,
        /// a 5xx, a refusal other than 404, or a reply that didn't decode),
        /// so whether Silo has requests isn't known.
        case failed
        /// On, set up on the server and allowed for this profile.
        case usable
        /// On and set up, but Silo refuses this account or profile, so no
        /// request service is offered at all.
        case denied
        /// Off, not set up, or not supported: not Silo, a v1-only Silo, or
        /// a server that answers 404.
        case unavailable
    }

    /// `.unknown` after every reset, so Silo request entry points stay
    /// hidden while the first check runs.
    private(set) var availability: Availability = .unknown

    var isEnabled: Bool { availability == .usable }

    /// Bumped by `reset()`, so a check that finishes after a sign-out or
    /// profile switch can't set the next account's answer.
    private var generation = 0
    private let api: VividAPI

    init(api: VividAPI = .shared) {
        self.api = api
    }

    /// Changes with every reset and with the active server and profile, so
    /// a request answer that arrives after a switch is dropped.
    var identity: String {
        let server = ServerRegistry.shared.activeServerId ?? ""
        let profile = AuthService.shared.profileId ?? ""
        return "\(generation):\(server):\(profile)"
    }

    /// No status (not Silo, or Silo without v2) means unavailable. Requests
    /// that are on and set up but not allowed are a denial, which Silo asks
    /// clients to respect by hiding the feature.
    nonisolated static func availability(for status: SiloRequestsStatus?) -> Availability {
        guard let status else { return .unavailable }
        if status.isUsable { return .usable }
        if status.requestsEnabled, status.state == "available", !status.allowed { return .denied }
        return .unavailable
    }

    /// A server that answers 404 has no requests. Any other failure keeps
    /// an answer the server already gave, and otherwise records `.failed`.
    func refresh() async {
        await refresh(retryingRefusal: true, retryingFailure: true)
    }

    /// Failed checks are tried again on their own, so callers that await
    /// `refresh()` aren't held up. The check never refreshes the session,
    /// so a first 401 can just mean the access token expired and another
    /// request is renewing it; it's tried again three seconds later, with
    /// nothing offered meanwhile. Any other failure, including a second
    /// 401, falls back to Seerr and is tried once more ten seconds later.
    private func refresh(retryingRefusal: Bool, retryingFailure: Bool) async {
        let started = generation
        let answer: Availability
        do {
            answer = Self.availability(for: try await api.siloRequestsStatus())
        } catch HTTPError.http(404, _) {
            answer = .unavailable
        } catch HTTPError.http(401, _) where retryingRefusal {
            retry(after: Self.refusalRetryDelay, started: started, retryingFailure: retryingFailure)
            return
        } catch {
            guard started == generation else { return }
            if availability == .unknown { availability = .failed }
            if retryingFailure { retry(after: Self.failureRetryDelay, started: started, retryingFailure: false) }
            return
        }
        guard started == generation else { return }
        availability = answer
    }

    private func retry(after delay: Duration, started: Int, retryingFailure: Bool) {
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, started == self.generation else { return }
            await self.refresh(retryingRefusal: false, retryingFailure: retryingFailure)
        }
    }

    private static let refusalRetryDelay: Duration = .seconds(3)
    private static let failureRetryDelay: Duration = .seconds(10)

    func reset() {
        generation &+= 1
        availability = .unknown
    }
}
