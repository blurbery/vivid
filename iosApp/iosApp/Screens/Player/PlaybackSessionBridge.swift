import Foundation
import OSLog
#if os(tvOS)
import TVServices
#endif

/// The server half of one player's playback: it starts the session, reports
/// progress, asks for new plans and stops.
///
/// Silo speaks Protocol V3, where a server decision stays provisional until
/// the player has actually opened its source (see
/// `commitPendingProtocolV3Transition`). Emby and Jellyfin sessions live in
/// `EmbyPlayback` and `JellyfinPlayback`, and the bridge only puts their
/// starts, reports and stops in order. Any `await` lets another call into the
/// actor, so every method claims or rechecks the state it relies on before it
/// suspends.
actor PlaybackSessionBridge {
    // MARK: - Types

    /// The Protocol V3 attempt the current Silo session belongs to.
    struct SiloAttempt {
        let playbackAttemptId: String
        var planAttemptId: String
        var planAttemptKey: String
        /// Every plan key this intent has tried, which a failure replan
        /// excludes.
        var triedPlanKeys: [String]
        var attemptCount: Int
        var clientQualityId: String
        /// Set once the viewer picks one of the plan's own qualities. Recovery
        /// replans then repeat that id instead of mapping it through the
        /// Settings quality ladder.
        var qualityIsServerOwned: Bool
        /// The bandwidth cap this attempt started with. Every replan sends it
        /// again, or recovery would quietly lift the limit.
        var bandwidthCapKbps: Int?
        var snapshot: ApplePlaybackV3CapabilitySnapshot
        var serverFeatures: [String]
        /// Settled by the start: the server restores the negotiated origin
        /// state on a replan anyway, so every replan repeats it. Changing it
        /// takes a new attempt.
        let negotiatedAuthorizedMediaOrigins: Bool
        var plan: PlaybackV3Plan
        /// Plan keys that already had their one retry through the API origin
        /// after failing on a proxy origin, since the ladder last restarted.
        var proxyOriginRetriedPlanKeys: Set<String> = []
        /// The plan the server kept for an API-origin retry, until its first
        /// frame shows the API origin plays what the proxy didn't.
        var apiOriginRetryPlanKey: String?
        /// Where this attempt stands with Silo's direct path.
        var direct: DirectUse = .notAsked
        /// Failures on a direct plan that nothing tied to the path, since a
        /// direct plan last reached its first frame. The first stays on the
        /// direct path; a second in a row leaves it.
        var directUnprovenFailures = 0
        /// The file this viewing asked for, which names the title for
        /// `regularOnlyFileIds`.
        var requestedFileId: Int?
        var movieLimit: MoviePlaybackLimit? = nil

        /// Enough to tell whether a replan that suspended has since been
        /// overtaken by a newer load or a stop.
        var stamp: AttemptStamp {
            AttemptStamp(playback: playbackAttemptId, plan: planAttemptId, key: planAttemptKey)
        }
    }

    /// One attempt's use of Silo's direct path. A title only ever moves one
    /// way: from the direct path to the regular one.
    enum DirectUse: Equatable {
        /// The start found no ready gateway, or this bridge may not ask. The
        /// attempt never asks.
        case notAsked
        /// The current plan plays through this gateway.
        case playing(SiloDirectGateway)
        /// The title left the direct path, or the server declined it. It
        /// isn't asked for again in this attempt.
        case left

        var gateway: SiloDirectGateway? {
            if case .playing(let gateway) = self { return gateway }
            return nil
        }
    }

    struct AttemptStamp: Equatable {
        let playback: String
        let plan: String
        let key: String
    }

    /// A start the server accepted, waiting to be adopted.
    struct AcceptedStart {
        let attempt: SiloAttempt
        let sessionId: String
        let version: FileVersion
        let session: PlaybackSessionResponse
        /// The receiver's stream, for an AirPlay receiver attempt.
        var receiverStream: AirPlayReceiverStream?
    }

    /// A server decision the player hasn't proved it can open yet, with the
    /// state it replaced. A cancelled or failed load can then put that state
    /// back without ever publishing a session and plan that never played,
    /// and a commit retires the replaced session exactly once.
    struct PendingDecision {
        let priorSessionId: String?
        let previousSession: PlaybackSessionResponse?
        let priorAttempt: SiloAttempt?
        let candidateSession: String
        let candidatePlan: String
        let commitEvent: String?
        let commitAttributes: [String: String]
    }

    struct InitialProtocolV3SubtitleIntent: Equatable {
        let ffmpegStreamIndex: Int?
        let combinedIndex: Int?
    }

    struct InitialProtocolV3SubtitlePreferences: Equatable {
        let preferredLanguage: String?
        let additionalPreferredLanguages: [String]
        let mode: SubtitleMode?
        let showForced: Bool
        let forcedOnly: Bool
        let preferAccessibilityTracks: Bool
        let disableWhenNoLanguageMatch: Bool
        let trackSignature: SubtitleTrackSignature?
    }

    // MARK: - State

    /// A stored resume point this close to the end starts the item again.
    static let nearEndRestartWindow: Double = 5
    /// How far inside the end a transient resume at or past it is moved.
    static let pastEndBackoff: Double = 0.25
    /// Failed Silo progress writes in a row before the session is logged as
    /// possibly stale.
    static let staleSessionFailureCount = 3
    /// Plans one intent may try, its first included: seven fallback replans
    /// in a row before recovery gives up. A replan that changes the intent
    /// (a track change, say) starts the count again, and seek re-anchors
    /// don't count.
    static let planAttemptLimit = 8

    static let playbackLog = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "Playback"
    )
    let logger = PlaybackSessionBridge.playbackLog

    /// Whether this bridge's Silo starts may ask for the direct path. Only
    /// the player's own bridge does: the embedded-subtitle probe, and any
    /// other bridge made for a side task, always plays the regular path.
    nonisolated let allowsDirectTransport: Bool
    let directConnection: SiloDirectConnection

    init(allowsDirectTransport: Bool = false, directConnection: SiloDirectConnection = .shared) {
        self.allowsDirectTransport = allowsDirectTransport
        self.directConnection = directConnection
    }

    var sessionId: String? {
        didSet {
            if sessionId != oldValue, !leavesNoTrace { progressCompletions = ProgressCompletions() }
        }
    }

    /// Whether this player leaves no trace, as its Silo starts say. Silo is
    /// then asked to keep nothing from any session, so each reports where it
    /// really is, and Vivid itself marks a finished title watched: once,
    /// however many sessions the title takes.
    var leavesNoTrace = false
    /// Set as a title begins on Live, so finishing the same one again counts
    /// again. A recovery or quality change isn't a new viewing.
    var startsNewViewing = false
    /// The last session's stop, until it's through.
    var stopping: Task<PlaybackProgressReportResult, Never>?
    /// Whose Silo sessions these are.
    var siloOwner: (server: String, profile: String?)?

    // Queued reports retain their own session's successes even when Stop
    // clears the session before draining the last writes.
    final class ProgressCompletions {
        var contentIds: Set<String> = []

        func pending(_ contentId: String?) -> String? {
            guard let contentId, !contentIds.contains(contentId) else { return nil }
            return contentId
        }
    }
    var progressCompletions = ProgressCompletions()
    var currentSession: PlaybackSessionResponse?

    /// The most recent progress write. Each write waits for the one before
    /// it, and stops and Jellyfin replacements wait for this one, so the
    /// server sees writes in order.
    var progressWriteTail: Task<PlaybackProgressReportResult, Never>?

    /// Failed Silo progress writes since the last success. Past
    /// `staleSessionFailureCount` the session is logged once as possibly
    /// gone on the server.
    var consecutiveProgressFailures = 0
    var emittedOrphanedSessionWarning = false

    var activeProtocolV3: SiloAttempt?
    #if DEBUG
    /// Stands in for Silo in tests: answers replans and takes the route
    /// events, so neither reaches a server.
    var debugReplanServer: (
        replan: @MainActor @Sendable (PlaybackV3ReplanRequest) async throws -> PlaybackV3DecisionResponse,
        event: @MainActor @Sendable (String) -> Void
    )?
    /// Stands in for the active profile's ID as a start is worked out, for a
    /// test device without one.
    var debugStartProfileId: String?
    #endif
    /// Files of titles that left the direct path in this player: the file
    /// asked for, the one Silo chose, and any a later replan chose. A
    /// replacement session for one of them (a renewal after the server lost
    /// the session) stays on the regular path; another title, or a new
    /// player, asks again.
    var regularOnlyFileIds: Set<Int> = []
    var protocolV3FirstFramePlanIds: Set<String> = []
    var pendingProtocolV3Transition: PendingDecision?

    // MARK: - Prepared start

    /// The next episode's start, worked out while Next Up shows (see
    /// `+PreparedStart`). The next start takes it, used or not.
    var preparedStart: PreparedStart?
    /// The preparation under way and the request it's for.
    var startPreparation: StartPreparationTask?
    /// How much of the last start came from a prepared one.
    var lastPreparedStartUse = PreparedStartUse.none

    // MARK: - Emby and Jellyfin sessions

    var embyPlayback: EmbyPlayback?
    /// Where a Silo session's start, reports, replans, stop and watched mark
    /// go. Tests give it a stand-in server.
    var playbackAPI = VividAPI.shared
    /// The Silo sessions that have reported a position of their own. Any
    /// other ends without one: Silo would save where it was asked to start,
    /// or where a replan put it.
    var positionedSiloSessions: Set<String> = []
    /// The plan of the Silo AirPlay receiver attempt, while one is live.
    var airPlayReceiverPlanId: String?
    #if os(iOS)
    /// AirPlay receiver sessions prepared but not yet committed, by server
    /// session id.
    var preparedAirPlayReceivers: [String: PreparedAirPlayReceiver] = [:]
    #endif
    var jellyfinPlayback: JellyfinPlayback?
    private var playingTracksGeneration: UInt64 = 0
    /// Every start and stop replaces this. A Jellyfin start that finds a
    /// different value has been overtaken and stops.
    var jellyfinStartAttempt = UUID()
    /// True while a Jellyfin start is replacing the current playback or a
    /// stop is retiring it. Reports and other starts and stops wait until it
    /// clears.
    var jellyfinTransitionInProgress = false
    /// The playback being replaced or stopped, so a terminal watched write
    /// that waited for the transition still reaches the item it was for.
    var jellyfinTransitionPlayback: JellyfinPlayback?

    /// The details the last start read and the file it chose from them, kept
    /// when the start then fails. Never cleared: a Retry can fail before it
    /// reads them again.
    private(set) var lastResolvedVersion: ResolvedVersion?
    struct ResolvedVersion: Sendable {
        let detail: WatchDetail
        let fileId: Int
    }

    func noteResolvedVersion(detail: WatchDetail, fileId: Int) {
        lastResolvedVersion = ResolvedVersion(detail: detail, fileId: fileId)
    }
    private var jellyfinTransitionWaiters: [CheckedContinuation<Void, Never>] = []
    /// The Jellyfin playback a progress report has gone out for, which is
    /// the one with a play session to stop at a position. One that never
    /// reported is stopped without saving a position.
    weak var reportedJellyfinPlayback: JellyfinPlayback?

    /// Returns once no Jellyfin start or stop is under way.
    func waitForJellyfinTransition() async {
        while jellyfinTransitionInProgress {
            await withCheckedContinuation { jellyfinTransitionWaiters.append($0) }
        }
    }

    /// Ends the current Jellyfin transition and lets everyone waiting on it
    /// carry on.
    func finishJellyfinTransition() {
        jellyfinTransitionInProgress = false
        jellyfinTransitionPlayback = nil
        let released = jellyfinTransitionWaiters
        jellyfinTransitionWaiters = []
        for waiter in released {
            waiter.resume()
        }
    }

    /// Throws `CancellationError` once the task is cancelled or a newer
    /// start or stop has replaced `attempt`.
    func validateJellyfinStart(_ attempt: UUID) throws {
        if Task.isCancelled || attempt != jellyfinStartAttempt {
            throw CancellationError()
        }
    }

    func reportNativePlaybackStarted(_ prepared: PreparedPlayback) async {
        if jellyfinTransitionInProgress { await waitForJellyfinTransition() }
        if let playback = jellyfinPlayback, playback.playSessionID == prepared.session.sessionId {
            try? await playback.ping()
            return
        }
        guard let playback = embyPlayback, playback.playSessionID == prepared.session.sessionId else { return }
        try? await playback.ping()
    }

    /// The tracks playing in an Emby or Jellyfin session, for its progress
    /// reports. Silo and downloads report positions only. Updates can arrive
    /// out of order, so an older `generation` never replaces a newer one.
    func updatePlayingTracks(_ tracks: MediaServerPlayingTracks, sessionID: String, generation: UInt64) async {
        guard generation > playingTracksGeneration else { return }
        playingTracksGeneration = generation
        if let playback = jellyfinPlayback, playback.playSessionID == sessionID {
            await playback.update(playingTracks: tracks)
        } else if let playback = embyPlayback, playback.playSessionID == sessionID {
            await playback.update(playingTracks: tracks)
        }
    }

    /// The Emby session's stream with fresh credentials, or nil once the
    /// session has changed or the sign-in no longer validates.
    func embyStreamRequest(sessionID: String) async -> StreamRequest? {
        guard let playback = embyPlayback, playback.playSessionID == sessionID else { return nil }
        do {
            try await playback.connection.validate()
            return playback.stream
        } catch {
            return nil
        }
    }

    /// The Jellyfin session's stream with fresh credentials, or nil once the
    /// session has changed or the sign-in no longer validates.
    func jellyfinStreamRequest(sessionID: String) async -> StreamRequest? {
        guard let playback = jellyfinPlayback, playback.playSessionID == sessionID else { return nil }
        do {
            try await playback.connection.validate()
            return playback.stream
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    /// A saved quality id, or nil for Auto.
    func normalizedQualityPreference(_ quality: String?) -> String? {
        let stored = ApplePlaybackQuality.normalizeStoredId(quality)
        if stored == ApplePlaybackQuality.autoId { return nil }
        return stored
    }

    /// What a start or replan sends as its quality preference: a rung of the
    /// ladder as its resolution alone, anything else as its server id.
    func serverQualityPreference(_ quality: String?) -> String {
        let id = ApplePlaybackQuality.protocolV3QualityId(quality)
        let isLadderRung = ApplePlaybackQuality.requestOptions.contains { $0.id == id }
        return isLadderRung ? AppleQualityAxes.split(id).resolution : id
    }

    static func trackIdentifier(fileId: Int, kind: String, index: Int) -> String {
        "file:\(fileId):\(kind):\(index)"
    }

    static func newPlanAttemptId() -> String {
        "apple-plan:\(UUID().uuidString.lowercased())"
    }

    static func unrecoverable(_ reason: String, _ message: String) -> PlaybackV3TerminalFailure {
        PlaybackV3TerminalFailure(reason: reason, message: message, retryable: false)
    }

    /// On an older saved resolution, with a file picked by hand or reused from last
    /// time, the request asks for that file's own resolution, so a 4K file
    /// isn't held to an old 720p setting; otherwise the preference goes as it
    /// is. Auto and Original never come here.
    func requestedQualityPreference(
        preferredQuality: String?,
        selectedVersion: FileVersion,
        hasManualSelection: Bool
    ) -> String? {
        hasManualSelection ? (selectedVersion.resolution ?? preferredQuality ?? "original") : preferredQuality
    }
}
