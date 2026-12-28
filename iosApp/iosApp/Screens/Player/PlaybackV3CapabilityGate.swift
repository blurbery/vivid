import Foundation

/// One Protocol V3 capability probe per server. Vivid needs the neutral plan
/// contract and header-authenticated media (credential-free URLs) before it
/// can hand a source URL to the engine. The in-flight probe is shared, so two
/// players starting together send one request.
actor PlaybackV3CapabilityGate {
    static let shared = PlaybackV3CapabilityGate()

    /// What the server advertises, as far as this client cares.
    /// `authorizedMediaOrigins` is optional and only decides which feature
    /// tokens a start request may negotiate.
    struct NeutralProtocolV3Capability: Equatable {
        let supported: Bool
        let authorizedMediaOrigins: Bool

        static let unsupported = NeutralProtocolV3Capability(
            supported: false,
            authorizedMediaOrigins: false
        )
    }

    private var availabilityByServerId: [String: NeutralProtocolV3Capability] = [:]
    private var probeByServerId: [String: Task<NeutralProtocolV3Capability, Error>] = [:]
    /// Servers whose proxy origin failed on this device while the API origin
    /// played the same plan, for this run of the app.
    private var proxyOriginFailedServerIds: Set<String> = []

    /// Records that the active server's proxy origin doesn't work from this
    /// device, so later starts there stay on the API origin, as they did
    /// before Vivid asked for proxy origins, instead of waiting for the proxy
    /// to fail again.
    func noteProxyOriginFailed() async {
        proxyOriginFailedServerIds.insert(await TokenStore.shared.getActiveServerId())
    }

    /// Whether starts on the active server should skip proxy origins.
    func skipsProxyOrigins() async -> Bool {
        proxyOriginFailedServerIds.contains(await TokenStore.shared.getActiveServerId())
    }

    /// Asks for proxy origins again on the active server: one that routes
    /// only through a proxy refuses a start without them.
    func clearProxyOriginFailure() async {
        proxyOriginFailedServerIds.remove(await TokenStore.shared.getActiveServerId())
    }

    /// The active server's capability, or a terminal failure asking the user
    /// to update a server without Protocol V3.
    @discardableResult
    func requireNeutralProtocolV3() async throws -> NeutralProtocolV3Capability {
        let serverId = await TokenStore.shared.getActiveServerId()
        let available = try await capability(forServer: serverId)
        guard available.supported else {
            throw PlaybackV3TerminalFailure(
                reason: "server_upgrade_required",
                message: "Your Silo server hasn't been updated to support the latest version of this app. Please update your server, or use an earlier compatible version of Vivid until the server has been updated.",
                retryable: false
            )
        }
        return available
    }

    #if DEBUG
    /// Answers for the active server without asking it, until cleared with nil.
    func answerForTesting(_ capability: NeutralProtocolV3Capability?) async {
        availabilityByServerId[await TokenStore.shared.getActiveServerId()] = capability
    }
    #endif

    private func capability(forServer serverId: String) async throws -> NeutralProtocolV3Capability {
        if let cached = availabilityByServerId[serverId] {
            return cached
        }
        let probe = probeByServerId[serverId] ?? startProbe(forServer: serverId)
        do {
            let available = try await probe.value
            // Support doesn't go away while the app runs, so only a positive
            // answer is kept. A negative one may just mean a rolling server
            // upgrade or proxy fix hasn't reached this device yet, so the next
            // Play probes again rather than needing a relaunch.
            if available.supported {
                availabilityByServerId[serverId] = available
            }
            probeByServerId[serverId] = nil
            return available
        } catch {
            probeByServerId[serverId] = nil
            throw error
        }
    }

    private func startProbe(forServer serverId: String) -> Task<NeutralProtocolV3Capability, Error> {
        let probe = Task<NeutralProtocolV3Capability, Error> {
            do {
                let capability = try await VividAPI.shared.playbackV3Capability()
                return NeutralProtocolV3Capability(
                    supported: PlaybackSessionBridge.supportsNeutralProtocolV3(capability),
                    authorizedMediaOrigins: Self.asksForAuthorizedMediaOrigins(capability)
                )
            } catch where PlaybackSessionBridge.isMissingProtocolV3Capability(error) {
                // A server without the capability route answers 404 or 405.
                return .unsupported
            }
        }
        probeByServerId[serverId] = probe
        return probe
    }

    /// Whether a start may ask for proxy media origins: whenever the server
    /// advertises them, on native v1 and v2 alike. Without the feature a
    /// header-authenticated attempt can't use proxy egress at all, so a
    /// server whose routing allows only proxy egress has no route for it.
    ///
    /// `StreamRequest` accepts the server's absolute
    /// `/stream/v3/{session}` proxy URLs for the attempt's own session only.
    /// The first failure of a proxy plan asks Silo for the same plan through
    /// its own origin (see `PlaybackSessionBridge.retriesProxyPlanOnAPIOrigin`).
    static func asksForAuthorizedMediaOrigins(_ capability: PlaybackV3CapabilityResponse) -> Bool {
        capability.features.contains(PlaybackProtocolV3.authorizedMediaOriginsFeature)
    }
}
