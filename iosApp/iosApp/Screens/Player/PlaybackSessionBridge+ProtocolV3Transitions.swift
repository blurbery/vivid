import Foundation
import OSLog

extension PlaybackSessionBridge {
    // MARK: - Protocol V3 transitions

    /// Holds a server decision as pending until Vivid commits the matching
    /// load, remembering the committed state in case it has to roll back.
    func holdPendingDecision(
        candidateSession: String,
        candidatePlan: String,
        commitEvent: String? = nil,
        commitAttributes: [String: String] = [:]
    ) {
        // A newer load replacing a candidate that never committed first puts
        // the committed state back and retires the abandoned allocation. A
        // replan of that same uncommitted candidate reuses its session, which
        // is about to be held again; retiring it would delete the session the
        // engine is about to read and leave playback retrying 404s.
        rollbackAnyPendingProtocolV3Transition(retainingSessionId: candidateSession)
        pendingProtocolV3Transition = PendingDecision(
            priorSessionId: sessionId,
            previousSession: currentSession,
            priorAttempt: activeProtocolV3,
            candidateSession: candidateSession,
            candidatePlan: candidatePlan,
            commitEvent: commitEvent,
            commitAttributes: commitAttributes
        )
    }

    /// Commits the server decision once Vivid's load has committed. False
    /// when a newer decision or a teardown got there first.
    func commitPendingProtocolV3Transition(_ prepared: PreparedPlayback) -> Bool {
        guard let pending = livePendingDecision(for: prepared) else { return false }
        pendingProtocolV3Transition = nil
        retireReplacedSession(of: pending)
        guard let event = pending.commitEvent, let committed = activeProtocolV3 else { return true }
        // Route telemetry is best effort, and awaiting it here would let a
        // teardown or a newer load into the actor between committing and
        // answering the player, which would then act on stale state.
        Task {
            await emitProtocolV3Event(
                active: committed,
                sessionId: pending.candidateSession,
                event: event,
                classification: nil,
                fallbackReason: nil,
                diagnostics: pending.commitAttributes
            )
        }
        return true
    }

    /// The committed session, but only while it still belongs to the exact
    /// plan the player is recovering, so the player can rebuild that plan
    /// with fresh request headers without moving the server's route ladder.
    func committedProtocolV3Session(
        planId expectedPlanId: String,
        sessionId expectedSessionId: String
    ) -> PlaybackSessionResponse? {
        let matches = pendingProtocolV3Transition == nil
            && sessionId == expectedSessionId
            && currentSession?.sessionId == expectedSessionId
            && activeProtocolV3?.plan.planId == expectedPlanId
        return matches ? currentSession : nil
    }

    /// Promotes a candidate Vivid couldn't open, only so the player can report
    /// that failed attempt and ask for the next route. It isn't a commit: no
    /// success event, no realtime binding and no first frame. The failed
    /// candidate does become the current attempt, because a V3 replan has to
    /// name the plan that actually failed.
    func promotePendingProtocolV3TransitionForRecovery(_ prepared: PreparedPlayback) -> Bool {
        guard let pending = livePendingDecision(for: prepared) else { return false }
        pendingProtocolV3Transition = nil
        retireReplacedSession(of: pending)
        return true
    }

    /// Puts back the last committed state after a bad URL, a cancellation or
    /// a failed load, and retires a separate candidate session. A replan on
    /// the same session only restores client state; the server keeps its own
    /// attempt history for the next replan.
    func rollbackPendingProtocolV3Transition(_ prepared: PreparedPlayback) {
        if pendingDecision(for: prepared) != nil {
            rollbackAnyPendingProtocolV3Transition()
        }
    }

    /// The pending decision, if it's the one for `prepared`.
    private func pendingDecision(for prepared: PreparedPlayback) -> PendingDecision? {
        guard let pending = pendingProtocolV3Transition,
              prepared.session.sessionId == pending.candidateSession,
              prepared.protocolV3?.plan.planId == pending.candidatePlan else {
            return nil
        }
        return pending
    }

    /// The pending decision for `prepared`, while its candidate is still the
    /// bridge's session and plan.
    private func livePendingDecision(for prepared: PreparedPlayback) -> PendingDecision? {
        guard let pending = pendingDecision(for: prepared),
              pending.candidateSession == sessionId,
              pending.candidatePlan == activeProtocolV3?.plan.planId else {
            return nil
        }
        return pending
    }

    /// Retires the session a committed or promoted decision replaced.
    private func retireReplacedSession(of pending: PendingDecision) {
        guard let prior = pending.priorSessionId, prior != pending.candidateSession else { return }
        stopStaleSession(prior)
    }

    /// `retainingSessionId` names a session the caller is about to hold
    /// again, which stays alive instead of being retired as abandoned.
    private func rollbackAnyPendingProtocolV3Transition(retainingSessionId: String? = nil) {
        guard let pending = pendingProtocolV3Transition else { return }
        pendingProtocolV3Transition = nil
        sessionId = pending.priorSessionId
        currentSession = pending.previousSession
        activeProtocolV3 = pending.priorAttempt
        let retire = Self.shouldRetireRolledBackCandidate(
            candidateSessionId: pending.candidateSession,
            priorSessionId: pending.priorSessionId,
            retainingSessionId: retainingSessionId
        )
        if retire {
            stopStaleSession(pending.candidateSession)
        }
    }

    /// The clean-up has to outlive the cancelled request that left the
    /// session behind, so it runs in its own task without the caller's
    /// cancellation. It's best effort; the server's idle timeout is the
    /// backstop.
    func stopStaleSession(_ staleSessionId: String) {
        Task {
            await self.retireAbandonedSession(staleSessionId, reason: "stale_allocation")
        }
    }

    /// Retires a session this client allocated but will never play. Nothing
    /// can recover a failure here (the server reclaims idle sessions itself),
    /// but a lingering session holds one of the viewer's slots, so it's
    /// logged.
    ///
    /// Silo counts a session as being where it was asked to start, and saves
    /// that when it stops. So one that never reported a position ends without
    /// one, and so does one told to with `withoutPosition`. It keeps nothing
    /// from one that leaves no trace.
    func retireAbandonedSession(_ abandonedSessionId: String, reason: String, withoutPosition: Bool = false) async {
        let hasPosition = positionedSiloSessions.remove(abandonedSessionId) != nil
        do {
            try await playbackAPI.stopPlayback(
                sessionId: abandonedSessionId, withoutPosition: !leavesNoTrace && (withoutPosition || !hasPosition))
        } catch {
            logger.error(
                "abandoned-session stop failed for \(abandonedSessionId, privacy: .public) (\(reason, privacy: .public)); server-side session may linger until idle timeout: \(MediaLogRedactor.sanitize(error), privacy: .public)"
            )
        }
    }
}
