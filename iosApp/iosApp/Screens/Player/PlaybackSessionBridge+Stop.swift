import Foundation
import OSLog
#if os(tvOS)
import TVServices
#endif

extension PlaybackSessionBridge {
    // MARK: - Stopping

    /// Retires the current session, exactly once.
    ///
    /// The actor can be re-entered at each `await` below (the route event,
    /// the final progress write and the DELETE), so the session id is taken
    /// and every session value cleared before the first of them. A second
    /// caller (a teardown racing an autoplay hand-over, say) then finds
    /// nothing to stop rather than sending a second final report and DELETE,
    /// and clearing late can't wipe out a new session adopted meanwhile.
    @discardableResult
    func stopSession(
        position: Double,
        isPaused: Bool,
        eligible: Bool,
        completedContentId: String? = nil,
        finalProgressAlreadyReported: Bool = false
    ) async -> PlaybackProgressReportResult {
        // Taking a new token also tells any Jellyfin start still running
        // that it has been overtaken.
        let stopToken = UUID()
        jellyfinStartAttempt = stopToken
        #if os(iOS)
        abandonPreparedAirPlayReceivers()
        #endif
        if jellyfinTransitionInProgress {
            await waitForJellyfinTransition()
            if jellyfinStartAttempt != stopToken { return .deferred }
        }
        guard let sid = sessionId else {
            // Flicking through Live's channels: the one before is let go
            // first, or a server that counts streams turns the next away.
            if leavesNoTrace { _ = await stopping?.value }
            return .transientFailure
        }
        let earlierWrite = progressWriteTail
        // Emby and Jellyfin never hear where a title that leaves no trace
        // had got to, even one that's been watched.
        let isNative = jellyfinPlayback != nil || embyPlayback != nil
        let reportsPosition = (eligible || completedContentId != nil) && !(isNative && leavesNoTrace)
        // The stop is always followed by the watched write, which clears the
        // resume point. A session that leaves no trace has none, so a mark
        // already made isn't made again.
        let completions = leavesNoTrace ? progressCompletions : nil
        let pendingCompletion = { completions.map { $0.pending(completedContentId) } ?? completedContentId }

        if let playback = jellyfinPlayback {
            jellyfinTransitionInProgress = true
            jellyfinTransitionPlayback = playback
            jellyfinPlayback = nil
            sessionId = nil
            currentSession = nil
            return await seeThrough { [self] in
                defer { finishJellyfinTransition() }
                _ = await earlierWrite?.value
                if !reportsPosition {
                    do {
                        try await playback.stopWithoutProgress()
                    } catch {
                        return .transientFailure
                    }
                    guard let contentId = pendingCompletion() else { return .deferred }
                    return await writeJellyfinCompletion(after: .success, contentId: contentId, playback: playback, completions: completions)
                }
                var outcome = PlaybackProgressReportResult.success
                do {
                    try await playback.report(position: position, isPaused: isPaused, stopping: true)
                } catch {
                    logger.warning("Jellyfin stop report failed: \(MediaLogRedactor.sanitize(error), privacy: .public)")
                    outcome = .transientFailure
                }
                return await writeJellyfinCompletion(after: outcome, contentId: completedContentId, playback: playback)
            }
        }

        if let playback = embyPlayback {
            embyPlayback = nil
            sessionId = nil
            currentSession = nil
            return await seeThrough { [self] in
                _ = await earlierWrite?.value
                do {
                    if !reportsPosition {
                        try await playback.stopWithoutProgress()
                        guard let contentId = pendingCompletion() else { return .deferred }
                        return await writeCompletion(after: .success, contentId: contentId, playback: playback, completions: completions)
                    }
                    try await playback.report(position: position, isPaused: isPaused, stopping: true)
                } catch {
                    return .transientFailure
                }
                return await writeCompletion(after: .success, contentId: completedContentId, playback: playback)
            }
        }

        // Silo. Everything session-scoped is cleared before the first await.
        let stoppingAttempt = activeProtocolV3
        let replacedSessionId = pendingProtocolV3Transition?.priorSessionId
        sessionId = nil
        currentSession = nil
        activeProtocolV3 = nil
        airPlayReceiverPlanId = nil
        pendingProtocolV3Transition = nil
        protocolV3FirstFramePlanIds.removeAll()
        consecutiveProgressFailures = 0
        emittedOrphanedSessionWarning = false

        let leavesNoTrace = leavesNoTrace
        return await seeThrough { [self] in
            _ = await earlierWrite?.value
            if let replacedSessionId, replacedSessionId != sid {
                stopStaleSession(replacedSessionId)
            }
            #if os(iOS) || os(tvOS)
            // Diagnostics attributes have no float type, so the position goes in
            // whole milliseconds.
            DiagTrace.breadcrumb(
                .essential,
                category: .playback,
                tag: "PlaybackSession",
                message: "playback session stopped",
                attrs: ["session_id": .string(sid), "position_ms": .int(Self.diagnosticsPositionMilliseconds(position))]
            )
            #endif

            if let stoppingAttempt {
                let stoppedAt = position.isFinite ? max(0, position) : 0
                await emitProtocolV3Event(
                    active: stoppingAttempt,
                    sessionId: sid,
                    event: "stopped",
                    classification: nil,
                    fallbackReason: nil,
                    diagnostics: ["target_source_position_seconds": String(stoppedAt)]
                )
            }

            var finalWrite: PlaybackProgressReportResult = finalProgressAlreadyReported ? .success : .transientFailure
            if reportsPosition, !finalProgressAlreadyReported, position.isFinite, position >= 0 {
                do {
                    try await playbackAPI.reportPlaybackProgress(
                        sessionId: sid, report: ProgressReport(position: position, isPaused: isPaused))
                    if position > 0 { positionedSiloSessions.insert(sid) }
                    finalWrite = .success
                } catch {
                    finalWrite = Self.isPlaybackSessionMissing(error) ? .missingSession : .transientFailure
                    logger.warning(
                        "final stop-session progress report failed for \(sid, privacy: .public): \(MediaLogRedactor.sanitize(error), privacy: .public)"
                    )
                }
            }

            // One that may not report ends without a position, in the same request:
            // a report of its own could be lost and the stop still arrive. Silo
            // keeps none from a session that leaves no trace.
            let withoutPosition = !leavesNoTrace && (!reportsPosition || !positionedSiloSessions.contains(sid))
            positionedSiloSessions.remove(sid)
            do {
                try await playbackAPI.stopPlayback(sessionId: sid, withoutPosition: withoutPosition)
                if !reportsPosition, !finalProgressAlreadyReported { finalWrite = .deferred }
            } catch {
                if !reportsPosition, Self.isPlaybackSessionMissing(error) { finalWrite = .missingSession }
                // Best effort. The server ends idle sessions on its own, but a
                // missed DELETE holds the slot for longer, so it's logged.
                logger.error(
                    "stop-session DELETE failed for \(sid, privacy: .public); server-side session may linger until idle timeout: \(MediaLogRedactor.sanitize(error), privacy: .public)"
                )
            }

            #if os(tvOS)
            // The position moved, so the Top Shelf reloads.
            TVTopShelfContentProvider.topShelfContentDidChange()
            #endif
            return await writeCompletion(after: finalWrite, contentId: pendingCompletion(), playback: nil, completions: completions)
        }
    }

    /// Finishes what ends a session even if the load that began it has been
    /// overtaken: a cancelled stop leaves the stream open on the server until
    /// it times out.
    private func seeThrough(_ work: @escaping () async -> PlaybackProgressReportResult) async -> PlaybackProgressReportResult {
        let task = Task { await work() }
        stopping = task
        return await task.value
    }
}
