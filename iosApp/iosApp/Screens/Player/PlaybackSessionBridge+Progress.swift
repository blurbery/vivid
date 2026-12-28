import Foundation
import OSLog

extension PlaybackSessionBridge {
    // MARK: - Progress

    func drainHandoffProgress() async {
        _ = await progressWriteTail?.value
    }

    /// Proves the Silo session still accepts this sign-in by reporting
    /// progress. Throws `CancellationError` when the session changed (or for
    /// Emby, Jellyfin or an unusable position) and a URL error when the
    /// report failed.
    func refreshPlaybackAuthentication(sessionId expectedSession: String, position: Double, isPaused: Bool) async throws {
        guard sessionId == expectedSession, embyPlayback == nil, jellyfinPlayback == nil,
              position.isFinite, position >= 0 else { throw CancellationError() }
        let result = await reportProgress(position: position, isPaused: isPaused, eligible: position > 0)
        guard result == .success || result == .deferred else { throw URLError(.cannotConnectToHost) }
        guard sessionId == expectedSession else { throw CancellationError() }
    }

    /// Reports the position to the current session, after any earlier write.
    /// An ineligible position (before the first frame) only pings Emby and
    /// Jellyfin and reports zero to Silo; Silo answers `deferred` only when
    /// that zero write succeeds. A Silo session that leaves no trace reports
    /// where it is either way. A `completedContentId` makes the position
    /// eligible and marks that item watched: Emby and Jellyfin only after a
    /// successful report, Silo whatever the position write returned.
    func reportProgress(position: Double, isPaused: Bool, eligible: Bool, completedContentId: String? = nil,
                        skipsConfirmedCompletion: Bool = false) async -> PlaybackProgressReportResult {
        if jellyfinTransitionInProgress {
            let expectedSession = sessionId
            let completingPlayback = jellyfinTransitionPlayback
            await waitForJellyfinTransition()
            // A sample from the old stream must not become the new stream's position.
            if expectedSession == nil || sessionId != expectedSession {
                // A terminal watched write still belongs to the captured account and item.
                if let completedContentId, let completingPlayback {
                    return await writeJellyfinCompletion(after: .deferred, contentId: completedContentId, playback: completingPlayback)
                }
                return .deferred
            }
        }
        guard let sid = sessionId, position.isFinite, position >= 0 else { return .transientFailure }
        let emby = embyPlayback
        let jellyfin = jellyfinPlayback
        let eligible = eligible || completedContentId != nil
        let completions = progressCompletions
        let prior = progressWriteTail
        let write = Task { [self] in
            _ = await prior?.value
            // Only the ten-second timer skips a confirmed completion. A
            // position sent while closing or leaving the app must be followed
            // by the watched write, which clears the resume point on Silo.
            // One that leaves no trace has no resume point to clear.
            let pendingCompletion = skipsConfirmedCompletion || leavesNoTrace
                ? completions.pending(completedContentId) : completedContentId
            if let playback = jellyfin {
                guard eligible, !leavesNoTrace else {
                    do {
                        try await playback.ping()
                    } catch {
                        return PlaybackProgressReportResult.transientFailure
                    }
                    guard completedContentId != nil else { return PlaybackProgressReportResult.deferred }
                    return await writeJellyfinCompletion(after: .success, contentId: pendingCompletion, playback: playback, completions: completions)
                }
                do {
                    try await playback.report(position: position, isPaused: isPaused)
                    self.reportedJellyfinPlayback = playback
                    return await writeJellyfinCompletion(after: .success, contentId: pendingCompletion, playback: playback, completions: completions)
                } catch {
                    return .transientFailure
                }
            }
            if let playback = emby {
                guard eligible, !leavesNoTrace else {
                    do {
                        try await playback.ping()
                    } catch {
                        return PlaybackProgressReportResult.transientFailure
                    }
                    guard completedContentId != nil else { return PlaybackProgressReportResult.deferred }
                    return await writeCompletion(after: .success, contentId: pendingCompletion, playback: playback, completions: completions)
                }
                do {
                    try await playback.report(position: position, isPaused: isPaused)
                    return await writeCompletion(after: .success, contentId: pendingCompletion, playback: playback, completions: completions)
                } catch {
                    return .transientFailure
                }
            }
            let sendsPosition = eligible || leavesNoTrace
            let result = await writeSiloProgress(
                sessionId: sid, position: sendsPosition ? position : 0, isPaused: isPaused, eligible: sendsPosition)
            return await writeCompletion(
                after: !eligible && result == .success ? .deferred : result,
                contentId: pendingCompletion,
                playback: nil, completions: completions
            )
        }
        progressWriteTail = write
        return await write.value
    }

    /// Marks `contentId` watched on Emby (with `playback`) or Silo. Ordered
    /// after the position writes, Stop included, so a server's resume rules
    /// can't undo Vivid's credits or percentage completion decision. A failed
    /// write turns `result` into `transientFailure`, keeping `missingSession`.
    func writeCompletion(after result: PlaybackProgressReportResult,
                                 contentId: String?, playback: EmbyPlayback?,
                                 completions: ProgressCompletions? = nil) async -> PlaybackProgressReportResult {
        guard let contentId else { return result }
        do {
            if let playback {
                let connection = await playback.connection
                guard let userID = connection.userID else { return .transientFailure }
                let item = try await connection.object(
                    "GET", "/Users/\(EmbyConnection.id(userID))/Items/\(EmbyConnection.id(contentId))"
                )
                // Emby's played action can bump play counts, so it's only
                // sent when the position or Stop write left the item unwatched
                // or with a resume point.
                if Self.needsPlayedWrite(item) {
                    _ = try await connection.request(
                        "POST", "/Users/\(EmbyConnection.id(userID))/PlayedItems/\(EmbyConnection.id(contentId))"
                    )
                }
                WatchedMarkChange.post(contentId: contentId, played: true, auth: connection.identity)
                #if os(iOS)
                // Series monitoring keeps the next unwatched episodes.
                await DownloadManager.shared.noteWatchedStateChanged()
                #endif
                await MDBListSyncStore.shared.completedWatch(contentID: contentId, expected: connection.identity)
                await SimklSyncStore.shared.completedWatch(contentID: contentId, expected: connection.identity)
                await TraktSyncStore.shared.completedWatch(contentID: contentId, expected: connection.identity)
            } else {
                // The mark goes to whoever is signed in now, and that can be
                // someone else by the time a slow one is sent.
                if let siloOwner, let current = await Self.currentOwner(), current != siloOwner {
                    throw HTTPError.requestIdentityChanged
                }
                try await playbackAPI.setWatched(contentId: contentId, played: true)
            }
            completions?.contentIds.insert(contentId)
            return result
        } catch {
            logger.warning("Watched completion write failed: \(MediaLogRedactor.sanitize(error), privacy: .public)")
            if case .sessionEnded = result { return result }
            return result == .missingSession ? .missingSession : .transientFailure
        }
    }

    /// `writeCompletion` for Jellyfin, which has its own played routes.
    func writeJellyfinCompletion(after result: PlaybackProgressReportResult,
                                         contentId: String?, playback: JellyfinPlayback?,
                                         completions: ProgressCompletions? = nil) async -> PlaybackProgressReportResult {
        guard let contentId else { return result }
        do {
            if let playback {
                let connection = await playback.connection
                guard connection.userID != nil else { return .transientFailure }
                let item = try await connection.object("GET", "/Items/\(JellyfinConnection.id(contentId))")
                // Jellyfin's played action can bump play counts, so it's only
                // sent when the position or Stop write left the item unwatched
                // or with a resume point.
                if Self.needsPlayedWrite(item) {
                    _ = try await connection.request("POST", "/UserPlayedItems/\(JellyfinConnection.id(contentId))")
                }
                WatchedMarkChange.post(contentId: contentId, played: true, auth: connection.identity)
                #if os(iOS)
                // Series monitoring keeps the next unwatched episodes.
                await DownloadManager.shared.noteWatchedStateChanged()
                #endif
                await MDBListSyncStore.shared.completedWatch(contentID: contentId, expected: connection.identity)
                await SimklSyncStore.shared.completedWatch(contentID: contentId, expected: connection.identity)
                await TraktSyncStore.shared.completedWatch(contentID: contentId, expected: connection.identity)
            } else {
                try await VividAPI.shared.setWatched(contentId: contentId, played: true)
            }
            completions?.contentIds.insert(contentId)
            return result
        } catch {
            logger.warning("Watched completion write failed: \(MediaLogRedactor.sanitize(error), privacy: .public)")
            if case .sessionEnded = result { return result }
            return result == .missingSession ? .missingSession : .transientFailure
        }
    }

    /// Whether a finished Emby or Jellyfin item still needs the played action.
    /// Credits can start before the server's own completion limit (90% by
    /// default). A position reported there is kept as a resume point even
    /// when the item is already played, and the played action clears it.
    private static func needsPlayedWrite(_ item: [String: Any]) -> Bool {
        let userData = item["UserData"] as? [String: Any]
        let resumeTicks = (userData?["PlaybackPositionTicks"] as? NSNumber)?.int64Value ?? 0
        return userData?["Played"] as? Bool != true || resumeTicks > 0
    }

    private func writeSiloProgress(sessionId sid: String, position: Double, isPaused: Bool, eligible: Bool) async -> PlaybackProgressReportResult {
        do {
            try await playbackAPI.reportPlaybackProgress(sessionId: sid, report: ProgressReport(position: position, isPaused: isPaused))
            if !eligible {
                // Its place may be older than another device's by now, so
                // however this session ends, it ends without one.
                positionedSiloSessions.remove(sid)
            } else if position > 0 {
                positionedSiloSessions.insert(sid)
            }
        } catch {
            return noteSiloProgressFailure(error, sessionId: sid)
        }
        consecutiveProgressFailures = 0
        emittedOrphanedSessionWarning = false
        return .success
    }

    /// Counts and logs a failed Silo progress write, and says whether the
    /// session is gone or the failure may pass.
    private func noteSiloProgressFailure(_ error: Error, sessionId sid: String) -> PlaybackProgressReportResult {
        consecutiveProgressFailures += 1
        logger.warning(
            "reportProgress failed for session \(sid, privacy: .public) (consecutive=\(self.consecutiveProgressFailures)): \(MediaLogRedactor.sanitize(error), privacy: .public)"
        )
        if Self.isPlaybackSessionMissing(error) {
            emittedOrphanedSessionWarning = true
            logger.error("playback session \(sid, privacy: .public) no longer exists on server; renewal required")
            return .missingSession
        }
        if let end = Self.playbackSessionEnd(error) {
            emittedOrphanedSessionWarning = true
            logger.error("playback session \(sid, privacy: .public) was ended by the server (\(end.reason.rawValue, privacy: .public)); leaving playback")
            return .sessionEnded(end)
        }
        let shouldWarn = !emittedOrphanedSessionWarning && consecutiveProgressFailures >= Self.staleSessionFailureCount
        if shouldWarn {
            emittedOrphanedSessionWarning = true
            logger.error(
                "playback session \(sid, privacy: .public) progress reporting has failed \(self.consecutiveProgressFailures) consecutive times; server-side session may be stale"
            )
        }
        return .transientFailure
    }

    /// Sends a position recorded offline to the server. False for a blank
    /// id, an unusable position or a request that failed.
    func syncProgress(
        contentId: String,
        position: Double,
        duration: Double,
        forceOverwrite: Bool
    ) async -> Bool {
        let hasContent = !contentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasContent, position.isFinite, position >= 0 else { return false }
        let knownDuration = duration.isFinite && duration > 0 ? duration : 0
        do {
            try await VividAPI.shared.syncProgress(
                mediaItemId: contentId,
                position: position,
                duration: knownDuration,
                forceOverwrite: forceOverwrite
            )
        } catch {
            logger.warning(
                "syncProgress failed for \(contentId, privacy: .public) at \(position, privacy: .public): \(MediaLogRedactor.sanitize(error), privacy: .public)"
            )
            return false
        }
        return true
    }
}
