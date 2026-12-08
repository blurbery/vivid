import Foundation

/// Whether the active Silo account and profile can use Silo's own media
/// requests. `AuthService` and `ServerRegistry` reset it on sign-out and
/// profile or server switches, and the app root checks it again at session
/// start and on each foreground.
@MainActor
@Observable
final class RequestsFeatureStore {
    static let shared = RequestsFeatureStore()

    /// False until a check reports requests on and allowed, so Silo request
    /// entry points stay hidden while the first check runs. Always false for
    /// Emby, Jellyfin and Silo servers that don't speak v2.
    private(set) var isEnabled = false

    /// Bumped by `reset()`, so a check that finishes after a sign-out or
    /// profile switch can't set the next account's flag.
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

    /// A server that answers 404 has no requests, which turns the flag off.
    /// Any other failure keeps the current value; the next foreground or
    /// sign-in checks again.
    func refresh() async {
        await refresh(retryingRefusal: true)
    }

    /// The check never refreshes the session, so a 401 at launch can just
    /// mean the access token expired and another request is renewing it.
    /// One more try a few seconds later picks up the new token. It runs on
    /// its own, so callers that await `refresh()` aren't held up.
    private func refresh(retryingRefusal: Bool) async {
        let started = generation
        let enabled: Bool
        do {
            enabled = try await api.siloRequestsStatus()?.isUsable ?? false
        } catch HTTPError.http(404, _) {
            enabled = false
        } catch HTTPError.http(401, _) where retryingRefusal {
            Task { [weak self] in
                try? await Task.sleep(for: Self.refusalRetryDelay)
                guard let self, started == self.generation else { return }
                await self.refresh(retryingRefusal: false)
            }
            return
        } catch {
            return
        }
        guard started == generation else { return }
        isEnabled = enabled
    }

    private static let refusalRetryDelay: Duration = .seconds(3)

    func reset() {
        generation &+= 1
        isEnabled = false
    }
}
