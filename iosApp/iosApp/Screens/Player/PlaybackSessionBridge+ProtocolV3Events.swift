import Foundation
import OSLog

extension PlaybackSessionBridge {
    // MARK: - Protocol V3 route events

    func reportProtocolV3PlanExecutionStarted(_ prepared: PreparedPlayback) async {
        guard let attempt = activeProtocolV3,
              let liveSessionId = sessionId,
              liveSessionId == prepared.session.sessionId,
              attempt.plan.planId == prepared.protocolV3?.plan.planId else { return }
        await reportRuntimeCorrections(of: attempt, sessionId: liveSessionId, stage: "applied")
    }

    /// Reports a plan's first frame, once per plan, and then its runtime
    /// corrections as succeeded.
    func reportProtocolV3FirstFrame(
        planId expectedPlanId: String,
        sessionId expectedSessionId: String,
        milliseconds: Int?
    ) async {
        guard let attempt = activeProtocolV3,
              let liveSessionId = sessionId,
              liveSessionId == expectedSessionId,
              attempt.plan.planId == expectedPlanId,
              protocolV3FirstFramePlanIds.insert(attempt.plan.planId).inserted else { return }
        if let rescued = attempt.apiOriginRetryPlanKey, rescued == attempt.planAttemptKey {
            // The plan the proxy couldn't deliver plays from the API origin,
            // so later starts on this server skip the proxy (see
            // `PlaybackV3CapabilityGate.noteProxyOriginFailed`).
            activeProtocolV3?.apiOriginRetryPlanKey = nil
            await PlaybackV3CapabilityGate.shared.noteProxyOriginFailed()
        }
        if let gateway = attempt.direct.gateway {
            // A direct plan that plays is the path working: the connection
            // clears its earlier failures once this has lasted a while.
            activeProtocolV3?.directUnprovenFailures = 0
            directConnection.noteDirectSuccess(gateway)
        }
        let diagnostics = milliseconds.map { ["first_frame_ms": String(max(0, $0))] } ?? [:]
        await emitProtocolV3Event(
            active: attempt,
            sessionId: liveSessionId,
            event: "first_frame",
            classification: nil,
            fallbackReason: nil,
            diagnostics: diagnostics
        )
        await reportRuntimeCorrections(of: attempt, sessionId: liveSessionId, stage: "succeeded")
    }

    /// One `runtime_correction_<stage>` event per correction in the plan.
    private func reportRuntimeCorrections(of attempt: SiloAttempt, sessionId: String, stage: String) async {
        for correction in attempt.plan.runtimeCorrections {
            await emitProtocolV3Event(
                active: attempt,
                sessionId: sessionId,
                event: "runtime_correction_\(stage)",
                classification: nil,
                fallbackReason: nil,
                diagnostics: ["correction_id": correction, "correction_stage": stage]
            )
        }
    }

    func emitProtocolV3Event(
        active attempt: SiloAttempt,
        sessionId: String,
        event: String,
        classification: String?,
        fallbackReason: String?,
        diagnostics: [String: String]
    ) async {
        let routeEvent = PlaybackV3RouteEvent(
            protocolVersion: PlaybackProtocolV3.version,
            playbackAttemptId: attempt.playbackAttemptId,
            sessionId: sessionId,
            planId: attempt.plan.planId,
            planAttemptId: attempt.planAttemptId,
            planAttemptKey: attempt.planAttemptKey,
            event: event,
            failureClassification: classification,
            fallbackReason: fallbackReason,
            appliedQuirkIds: attempt.plan.appliedQuirks.map(\.id),
            quirkRegistryRevision: attempt.plan.appliedQuirks.first?.registryRevision,
            outputContextId: attempt.snapshot.outputContextId,
            diagnostics: diagnostics
        )
        #if DEBUG
        if let debugReplanServer {
            await debugReplanServer.event(routeEvent.event)
            return
        }
        #endif
        do {
            try await VividAPI.shared.reportPlaybackRouteEventV3(routeEvent)
        } catch {
            logger.warning("Protocol V3 route event \(routeEvent.event, privacy: .public) failed: \(MediaLogRedactor.sanitize(error), privacy: .public)")
        }
    }

    func emitProtocolV3Terminal(
        active attempt: SiloAttempt,
        sessionId: String,
        reason: String,
        message: String
    ) async {
        #if os(iOS) || os(tvOS)
        // Every dead end of the route ladder passes through here, so this one
        // breadcrumb covers them all. `reason` is the server's stable token;
        // the prose `message` is deliberately left out.
        DiagTrace.breadcrumb(
            .essential,
            level: .error,
            category: .playback,
            tag: "PlaybackSession",
            message: "protocol v3 route exhausted",
            attrs: [
                "session_id": .string(sessionId),
                "reason": .string(reason),
                "play_method": .string(attempt.plan.delivery),
            ]
        )
        #endif
        await emitProtocolV3Event(
            active: attempt,
            sessionId: sessionId,
            event: "terminal",
            classification: nil,
            fallbackReason: reason,
            diagnostics: ["error_cause": String(message.prefix(512))]
        )
    }
}
