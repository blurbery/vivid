import Foundation
import OSLog

/// A Silo session the server ended for good.
///
/// Silo ends a session that stays paused past the administrator's timeout
/// (15 minutes by default), and an administrator can end one too. From then
/// on its progress, replan and control-ticket requests answer `410`, and its
/// media requests are refused. Silo's contract is that the player leaves
/// rather than starting a new session, so the item stops at the Retry screen
/// with the reason, as soon as a progress report or a replan hears it,
/// instead of playing out what the engine has buffered and failing later.
/// Retry starts a fresh session where playback stopped. After a pause that
/// was too long the screen isn't a failure: it says so, and Retry is Resume.
extension PlayerViewModel {
    /// Playback stopped only because Silo's paused timeout ran out.
    var endedByLongPause: Bool { error == SiloPlaybackSessionEnd.pausedTimeoutMessage }

    /// Leaves playback for a session Silo ended. `expectedSessionId` is the
    /// session the answer was about: an answer about one a replan or a new
    /// load has already replaced changes nothing, and returns false. After a
    /// confirmed end of the item it only stops the progress reports.
    @discardableResult
    func leaveServerEndedSession(_ end: SiloPlaybackSessionEnd, source: String, expectedSessionId: String?) -> Bool {
        guard !isDisposed, let expectedSessionId, activePlaybackSessionId == expectedSessionId else { return false }
        if hasReachedEndOfFile {
            // A finished item paused on its end or Next Up screen has nothing
            // to resume: stop reporting quietly and leave that screen as it is.
            Self.logger.info(
                "Playback session ended by the server after the end of the item reason=\(end.reason.rawValue, privacy: .public)"
            )
            progressTask?.cancel()
            progressTask = nil
            return true
        }
        Self.logger.warning(
            "Playback session ended by the server reason=\(end.reason.rawValue, privacy: .public) source=\(source, privacy: .public)"
        )
        #if DEBUG
        testRecorder?.record(.serverEndedSession(end.reason.rawValue))
        #endif
        finishQueuedStart(started: false)
        suppressNextUpForPlaybackFailure()
        #if os(iOS) || os(tvOS)
        // The server's own end, not a playback failure: no failure report.
        DiagTrace.breadcrumb(
            .essential,
            level: .warning,
            category: .playback,
            tag: "Player",
            message: "playback session ended by server",
            attrs: [
                "reason": .string(end.reason.rawValue),
                "play_method": .string(activeRouteLabel),
                "position_ms": .int(PlaybackSessionBridge.diagnosticsPositionMilliseconds(currentTime)),
            ]
        )
        #endif
        // No last progress write: the session takes none now, and the
        // position it last accepted is the resume point.
        progressTask?.cancel()
        progressTask = nil
        staleSessionRecoveryTask?.cancel()
        staleSessionRecoveryTask = nil
        // A replan still out belongs to the ended session. Moving the stream
        // generation on retires it, so a late answer can neither restore the
        // old state nor put a failure over this end.
        streamLoadGeneration &+= 1
        protocolV3ReplanTask?.cancel()
        protocolV3ReplanTask = nil
        seekReplanTask?.cancel()
        seekReplanTask = nil
        let realtime = realtimeClient
        Task { await realtime?.unbind() }
        disposeVividPlayback()
        activePlaybackSessionId = nil
        activePreparedProtocolV3 = nil
        error = end.userMessage
        isLoading = false
        isPlaying = false
        reportProgrammeFailure(.service)
        return true
    }
}
