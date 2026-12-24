import Foundation

extension PlaybackSessionBridge {
    // MARK: - Protocol V3 replan

    struct RefusedPickerChange: Error {
        let sessionID: String
        let stamp: AttemptStamp
        /// Nil when the answer was refused for being another cut.
        let limit: MoviePlaybackLimit?
    }

    nonisolated static func canRefusePickerChange(operation: String, live: String, replacement: String) -> Bool {
        live != replacement && (operation == PlaybackProtocolV3.ReplanOperation.qualityChange ||
                                operation == PlaybackProtocolV3.ReplanOperation.trackChange)
    }

    /// Asks Silo for the next plan after a failure, or for the same route
    /// with a different track, quality, output or seek position. Returns nil
    /// with no Silo session, or for a seek re-anchor the server doesn't
    /// offer. Throws `CancellationError` when a newer load or a stop took
    /// over while the request was out.
    ///
    /// `mayResend` is asked when the request got no answer. If it says yes,
    /// the same request goes out once more: Silo knows it by its ID, so if
    /// it handled the first one it sends that answer again. Were the first
    /// still running, Silo would hold the second until it's done.
    func replanProtocolV3(
        watchDetail: WatchDetail,
        position: Double,
        classification: String,
        message: String,
        operation: String? = nil,
        qualityPreference: String? = nil,
        audioTrackIndex: Int? = nil,
        subtitleTrackIndex: Int? = nil,
        outputRouteSnapshot: ApplePlaybackV3CapabilitySnapshot? = nil,
        mayResend: (@MainActor @Sendable () async throws -> Bool)? = nil
    ) async throws -> PreparedPlayback? {
        guard var attempt = activeProtocolV3, let liveSessionId = sessionId else { return nil }
        // Settled only now, because the operation depends on what the server
        // advertised for this attempt.
        var operation = operation
            ?? Self.replanOperation(forClassification: classification, serverFeatures: attempt.serverFeatures)
        var classification = classification
        var message = message
        let stamp = attempt.stamp
        // A plan on Silo's direct path. What a failure of it does depends on
        // what failed (see `directReplanDecision`): a failure of the path
        // leaves the path, and a failure of the media or the device takes the
        // ordinary ladder, still on the direct path. An intent (a track,
        // quality or output change) and a seek re-anchor keep the path while
        // the gateway that carries it is still up, because Silo reads each
        // replan's own field.
        let directGateway = attempt.direct.gateway
        let isSeek = operation == PlaybackProtocolV3.ReplanOperation.seekReanchor
        // A seek stays on the session's path as far as Silo is concerned, so
        // it only needs the engine still up. Anything planned afresh asks
        // again only while the path is confirmed right now.
        let failureClass = Self.directFailureClass(classification: classification, message: message)
        // Only a failure nothing classifies needs the engine's word on its
        // path, and only then is the engine asked.
        var evidence: SiloDirectPathEvidence?
        if let directGateway, failureClass == .unknown,
           Self.isFailureReplan(operation: operation, classification: classification) {
            evidence = await directConnection.pathEvidence(for: directGateway)
            guard isStillCurrent(stamp, sessionId: liveSessionId) else { throw CancellationError() }
            // A first frame that arrived while the engine was asked resets
            // the count on the stored attempt, not on this copy.
            if let live = activeProtocolV3?.directUnprovenFailures { attempt.directUnprovenFailures = live }
        }
        // Read after the engine was asked: that check can confirm a path and
        // make the same gateway usable again.
        let gatewayIsUsable = directGateway.map { gateway in
            isSeek ? directConnection.isLive(gateway) : directConnection.canContinue(on: gateway)
        } ?? false
        let directDecision = Self.directReplanDecision(
            currentPlanIsDirect: directGateway != nil,
            operation: operation,
            classification: classification,
            gatewayIsUsable: gatewayIsUsable,
            failureClass: failureClass,
            evidence: evidence,
            unprovenFailures: attempt.directUnprovenFailures
        )
        if directDecision == .leaveInsteadOfReanchor {
            // The gateway went away under a plan Silo would keep on the
            // direct path through a re-anchor. Ask for the same position as
            // a path failure instead, which moves it to the regular path.
            operation = PlaybackProtocolV3.ReplanOperation.failureRecovery
            classification = Self.directPathUnavailableClassification
            message = "The direct connection was no longer available."
        }
        let leavesDirect = directDecision.leavesDirect
        // A plan that failed on a proxy origin may be sound while the proxy
        // isn't (unreachable from this device, or a URL Vivid won't use).
        // Silo answers `sourceRefused` on such a plan with the same plan
        // through its own origin, so the first failure of each proxy plan
        // asks for that, leaving its key out of the excluded set. A second
        // failure of the same key is an ordinary one. An output route change
        // restarts the ladder even as `failure_recovery`, so it never retries.
        let retriesOnAPIOrigin = operation == PlaybackProtocolV3.ReplanOperation.failureRecovery
            && classification != "output_route_changed"
            && Self.retriesProxyPlanOnAPIOrigin(
                streamURL: attempt.plan.stream.url,
                negotiatedAuthorizedMediaOrigins: attempt.negotiatedAuthorizedMediaOrigins,
                classification: classification,
                alreadyRetried: attempt.proxyOriginRetriedPlanKeys.contains(attempt.planAttemptKey)
            )
        // Leaving the direct path asks for the same plan too, so both are a
        // same-plan retry as far as the ladder goes.
        let retriesSamePlan = retriesOnAPIOrigin || leavesDirect
        // The same-plan retry costs no attempt, so the limit doesn't stop it;
        // an answer with another plan is held to the limit below.
        if attempt.attemptCount >= Self.planAttemptLimit, !retriesSamePlan {
            throw await endReplan(
                attempt,
                sessionId: liveSessionId,
                reason: "attempt_limit_reached",
                message: "Playback recovery exhausted the protocol V3 route ladder."
            )
        }

        let outputChanged = classification == "output_route_changed"
        if outputChanged {
            attempt.snapshot = outputRouteSnapshot ?? ApplePlaybackV3Capabilities.snapshot()
            cmpLog("[CMP-OUTPUT] phase=route_change \(attempt.snapshot.outputDiagnosticsLogFields)")
        }

        let isSeekReanchor = operation == PlaybackProtocolV3.ReplanOperation.seekReanchor
        if isSeekReanchor, !attempt.serverFeatures.contains(PlaybackProtocolV3.seekReanchorFeature) {
            return nil
        }
        let intentOperations: Set<String> = [
            PlaybackProtocolV3.ReplanOperation.trackChange,
            PlaybackProtocolV3.ReplanOperation.qualityChange,
            PlaybackProtocolV3.ReplanOperation.outputChange,
        ]
        // A new intent (or a new output) starts the route ladder over, a
        // failure rules out every plan key tried so far, and a seek re-anchor
        // stays on the current plan.
        let restartsLadder = intentOperations.contains(operation) || outputChanged
        let failedKey = attempt.planAttemptKey
        let excludedKeys = Self.excludedPlanKeys(
            tried: attempt.triedPlanKeys,
            current: failedKey,
            isSeekReanchor: isSeekReanchor,
            restartsLadder: restartsLadder,
            retriesOnAPIOrigin: retriesSamePlan
        )
        if restartsLadder {
            // A new intent starts a new ladder, and its proxy plans get their
            // retry again.
            attempt.proxyOriginRetriedPlanKeys = []
        }
        if retriesOnAPIOrigin {
            attempt.proxyOriginRetriedPlanKeys.insert(failedKey)
        }
        let tracks = requestedTracks(
            for: attempt,
            keepingPlanTracks: isSeekReanchor,
            classification: classification,
            audioIndex: audioTrackIndex,
            subtitleIndex: subtitleTrackIndex
        )
        let target = position.isFinite ? max(0, position) : 0

        let pick = qualityPreference.map {
            ApplePlaybackQuality.protocolV3Selection(requestedQualityId: $0, availableQualities: attempt.plan.availableQualities)
        }
        let clientQualityId = pick?.clientQualityId ?? attempt.clientQualityId
        let serverOwnsQuality = pick?.isServerOwned ?? attempt.qualityIsServerOwned
        let qualityForServer = pick?.serverPreference
            ?? (serverOwnsQuality ? clientQualityId : serverQualityPreference(clientQualityId))
        // A quality pick comes with its own cap, which can be none at all.
        let bandwidthCap: Int? = if let pick { pick.bandwidthCapKbps } else { attempt.bandwidthCapKbps }

        #if os(iOS) || os(tvOS)
        // The server's route event below is the real record, but it only
        // exists if its POST succeeds, and it lands in the server's telemetry
        // rather than the viewer's diagnostics. The viewer sees a replan as a
        // reload, so the diagnostics note that one happened, why and where,
        // leaving out the free-text message the classification already sums
        // up.
        //
        // A plan on the direct path also says what was decided about the
        // path and on what grounds, and an engine failure gives its code, so
        // a report can tell a path failure from a media one. These are read
        // here, after a re-anchor may have been turned into a path failure.
        var replanAttrs: [String: DiagLogAttributeValue] = [
            "session_id": .string(liveSessionId),
            "reason": .string(classification),
            "play_method": .string(attempt.plan.delivery),
            "position_ms": .int(Self.diagnosticsPositionMilliseconds(target)),
        ]
        let reportsFailure = Self.isFailureReplan(operation: operation, classification: classification)
        let directAttrs = Self.directReplanDiagnostics(
            decision: directDecision,
            failureClass: reportsFailure ? Self.directFailureClass(classification: classification, message: message) : nil,
            evidence: evidence
        )
        for (key, value) in directAttrs { replanAttrs[key] = .string(value) }
        if reportsFailure, let code = Self.engineFailureCode(fromMessage: message) {
            replanAttrs["failure_code"] = .int(code)
        }
        DiagTrace.breadcrumb(
            .essential,
            category: .playback,
            tag: "PlaybackSession",
            message: "protocol v3 replan requested",
            attrs: replanAttrs
        )
        #endif
        // Telemetry is best effort and mustn't hold up the route change with
        // a round trip of its own. The attempt is copied now, so a later
        // replan can't change which attempt the event names.
        let attemptForEvent = attempt
        let eventName = isSeekReanchor
            ? "seek_reanchor_requested"
            : restartsLadder ? "plan_invalidated" : "plan_failed"
        Task {
            await emitProtocolV3Event(
                active: attemptForEvent,
                sessionId: liveSessionId,
                event: eventName,
                classification: classification,
                fallbackReason: nil,
                diagnostics: ["error_cause": String(message.prefix(512))]
            )
        }
        guard isStillCurrent(stamp, sessionId: liveSessionId) else { throw CancellationError() }

        let request = PlaybackV3ReplanRequest(
            protocolVersion: PlaybackProtocolV3.version,
            // A replan can't add or drop the negotiated origin token, so it
            // repeats what the start chose.
            clientFeatures: ApplePlaybackV3Capabilities.startFeatures(authorizedMediaOrigins: attempt.negotiatedAuthorizedMediaOrigins),
            operation: operation,
            playbackAttemptId: attempt.playbackAttemptId,
            replanRequestId: "apple-replan:\(UUID().uuidString.lowercased())",
            failedPlanId: attempt.plan.planId,
            planAttemptId: attempt.planAttemptId,
            planAttemptKey: attempt.planAttemptKey,
            attemptedPlanKeys: excludedKeys,
            attemptCount: restartsLadder ? 1 : attempt.attemptCount,
            qualityPreference: qualityForServer,
            positionSeconds: target,
            metered: false,
            bandwidthEstimateKbps: nil,
            bandwidthCapKbps: bandwidthCap,
            selectedTracks: tracks,
            failure: Self.replanFailure(
                operation: operation,
                classification: retriesOnAPIOrigin ? PlaybackErrorKind.sourceRefused.rawValue : classification,
                message: message
            ),
            // Vivid never alters a server plan locally, so there's never a
            // change to fold into the server's next attempt key.
            localMutations: [],
            clientCapabilities: attempt.snapshot.capabilities,
            clientPlaybackContext: attempt.snapshot.context,
            mediaTransport: Self.requestedMediaTransport(direct: directDecision.asksForDirect)
        )
        if leavesDirect, let directGateway {
            // Recorded before the request, so the title never asks for the
            // direct path again even if this replan is interrupted.
            activeProtocolV3?.direct = .left
            attempt.direct = .left
            // Both the file asked for and the one Silo chose: a renewal asks
            // for the file that was playing.
            regularOnlyFileIds = Self.regularOnlyFiles(
                regularOnlyFileIds, leaving: true,
                requested: attempt.requestedFileId, playing: attempt.plan.effectiveMediaFileId)
            if directDecision == .leave(countsAgainstPath: true) || directDecision == .leaveInsteadOfReanchor {
                // The path failed: the engine stops rather than serve it
                // again, and the failure counts.
                let reason = Self.directFailureReason(classification: classification)
                SiloDirectDiagnostics.shared.playbackLeftDirect(reason: reason, classification: classification)
                directConnection.noteDirectFailure(directGateway, reason: reason)
            } else {
                // Nothing says the path failed. The title moves to the
                // regular path and the engine is left alone.
                SiloDirectDiagnostics.shared.playbackLeftDirect(reason: .leftAfterFailure, classification: classification)
            }
        } else if directDecision == .keepAfterFailure, failureClass == .unknown {
            activeProtocolV3?.directUnprovenFailures += 1
            attempt.directUnprovenFailures += 1
        }
        let response: PlaybackV3DecisionResponse
        do {
            response = try await sendReplan(request, sessionId: liveSessionId)
        } catch HTTPError.network(let underlying) {
            guard (underlying as? URLError)?.code != .cancelled, let mayResend, try await mayResend() else {
                throw HTTPError.network(underlying: underlying)
            }
            guard isStillCurrent(stamp, sessionId: liveSessionId) else { throw CancellationError() }
            logger.info("Protocol V3 replan got no answer while Vivid was away; sending it again")
            response = try await sendReplan(request, sessionId: liveSessionId)
        }
        let decision = response.validatedForApple()
        guard isStillCurrent(stamp, sessionId: liveSessionId) else {
            retireSupersededAllocation(decision)
            throw CancellationError()
        }

        // Read before anything can turn the answer down: whatever the reason,
        // a live session now on another cut can't stay open.
        let movedLiveSession = Self.movesLiveSession(
            liveSessionId, from: attempt.plan.effectiveMediaFileId, in: watchDetail.versions, by: response)

        let nextPlan: PlaybackV3Plan
        let nextSessionId: String
        switch decision {
        case .terminal(let terminal):
            await emitProtocolV3Terminal(active: attempt, sessionId: liveSessionId, reason: terminal.reason, message: terminal.message)
            throw PlaybackV3TerminalFailure(reason: terminal.reason, message: terminal.message, retryable: terminal.retryable)
        case .incompatible(let leftover):
            throw await endReplan(
                attempt,
                sessionId: liveSessionId,
                retiring: leftover,
                retireReason: "incompatible_replan_response",
                closesLiveSession: movedLiveSession,
                reason: "invalid_replan",
                message: "The server returned an incompatible protocol V3 replacement plan."
            )
        case .playable(let playablePlan, let allocated):
            nextPlan = playablePlan
            nextSessionId = allocated
        }

        guard Self.carriesHeaderMedia(response) else {
            throw await endReplan(
                attempt,
                sessionId: liveSessionId,
                retiring: nextSessionId,
                retireReason: "replan_without_header_authenticated_media",
                closesLiveSession: movedLiveSession,
                reason: "server_upgrade_required",
                message: "The server did not preserve authenticated media transport during replanning."
            )
        }
        do {
            try ApplePlaybackV3PlanAdapter.validate(nextPlan)
        } catch {
            await endReplan(
                attempt,
                sessionId: liveSessionId,
                retiring: nextSessionId,
                retireReason: "unexecutable_replan_plan",
                closesLiveSession: movedLiveSession,
                reason: "invalid_replan",
                message: error.localizedDescription
            )
            throw error
        }
        let nextKey = nextPlan.planAttemptKey
        if !isSeekReanchor, excludedKeys.contains(nextKey) {
            throw await endReplan(
                attempt,
                sessionId: liveSessionId,
                retiring: nextSessionId,
                retireReason: "replan_loop_detected",
                closesLiveSession: movedLiveSession,
                reason: "replan_loop_detected",
                message: "The server returned a protocol V3 plan that already failed on this output route."
            )
        }
        // A separately allocated change has not replaced the live session.
        // Retire only the candidate, then recheck ownership after the await.
        // The position is this cut's, so another one can't take it over.
        let leavesEdition = Self.leavesEdition(
            of: attempt.plan.effectiveMediaFileId, for: nextPlan.effectiveMediaFileId, in: watchDetail.versions)
        let limit = attempt.movieLimit.flatMap { $0.contentId == watchDetail.contentId ? $0 : nil }
        if leavesEdition || limit.map({ nextPlan.effectiveMediaFileId != $0.fileId }) == true,
           Self.canRefusePickerChange(operation: operation, live: liveSessionId, replacement: nextSessionId) {
            await retireAbandonedSession(nextSessionId, reason: "replan_effective_file_unavailable")
            guard isStillCurrent(stamp, sessionId: liveSessionId) else { throw CancellationError() }
            throw RefusedPickerChange(sessionID: liveSessionId, stamp: stamp, limit: limit)
        }
        guard let nextVersion = watchDetail.versions.first(where: { $0.fileId == nextPlan.effectiveMediaFileId }),
              attempt.movieLimit?.allows(contentId: watchDetail.contentId, version: nextVersion) != false,
              !leavesEdition else {
            throw await endReplan(
                attempt,
                sessionId: liveSessionId,
                retiring: nextSessionId,
                retireReason: "replan_effective_file_unavailable",
                closesLiveSession: true,
                reason: "effective_file_unavailable",
                message: "The replacement plan selected an unavailable media version."
            )
        }
        let nextSession = ApplePlaybackV3PlanAdapter.playbackSession(
            plan: nextPlan,
            sessionId: nextSessionId,
            selectedVersion: nextVersion,
            serverFeatures: response.serverFeatures
        )

        if isSeekReanchor {
            // A re-anchor moves the same plan to a new position. If anything
            // else changed, the server didn't do what it was asked.
            let faithful = nextSessionId == liveSessionId
                && response.serverFeatures.contains(PlaybackProtocolV3.seekReanchorFeature)
                && nextKey == attempt.planAttemptKey
                && Self.keepsRoute(of: attempt.plan, in: nextPlan)
            if !faithful {
                throw await endReplan(
                    attempt,
                    sessionId: liveSessionId,
                    retiring: nextSessionId,
                    retireReason: "invalid_seek_reanchor_response",
                    reason: "invalid_seek_reanchor_response",
                    message: "The server changed the route or playback intent during a V3 seek re-anchor."
                )
            }
            // Silo routes a re-anchor under its normal policy, so a plan it
            // had moved to the API origin can come back on the proxy, which
            // then deserves its retry again.
            if Self.isAbsoluteHTTPStreamURL(nextPlan.stream.url) {
                attempt.proxyOriginRetriedPlanKeys.remove(nextKey)
                // Its first frame now comes from the proxy, so it says
                // nothing against the proxy.
                attempt.apiOriginRetryPlanKey = nil
            }
        } else {
            if retriesSamePlan, nextKey != failedKey, attempt.attemptCount >= Self.planAttemptLimit {
                // Only the same plan was free; another one is a new rung.
                throw await endReplan(
                    attempt,
                    sessionId: liveSessionId,
                    retiring: nextSessionId,
                    retireReason: "attempt_limit_reached",
                    reason: "attempt_limit_reached",
                    message: "Playback recovery exhausted the protocol V3 route ladder."
                )
            }
            let ladder = Self.ladderAfterReplan(
                excluded: excludedKeys,
                failedKey: failedKey,
                nextKey: nextKey,
                attemptCount: attempt.attemptCount,
                restartsLadder: restartsLadder,
                retriesOnAPIOrigin: retriesSamePlan
            )
            attempt.planAttemptId = Self.newPlanAttemptId()
            attempt.planAttemptKey = nextKey
            attempt.triedPlanKeys = ladder.tried
            attempt.attemptCount = ladder.attemptCount
            // Only a proxy plan that came back through the API origin says
            // anything about the proxy; a plan that left the direct path
            // doesn't.
            attempt.apiOriginRetryPlanKey = retriesOnAPIOrigin && ladder.keptPlanOnRetry
                && !Self.isAbsoluteHTTPStreamURL(nextPlan.stream.url)
                ? nextKey
                : nil
        }
        attempt.serverFeatures = response.serverFeatures
        // A title on the regular path keeps it through a replan that picks
        // another file, so a renewal of that file stays regular too.
        regularOnlyFileIds = Self.regularOnlyFiles(
            regularOnlyFileIds, leaving: false,
            requested: attempt.requestedFileId, playing: attempt.plan.effectiveMediaFileId,
            next: nextPlan.effectiveMediaFileId)
        attempt.plan = nextPlan
        let previousDirect = attempt.direct
        attempt.direct = Self.directUse(
            asked: directDecision.asksForDirect ? directGateway : nil, plan: nextPlan, current: previousDirect)
        if previousDirect.gateway != nil {
            if attempt.direct.gateway != nil {
                SiloDirectDiagnostics.shared.playbackStayedDirect()
            } else {
                // Silo answered regular to a replan that asked to stay, or
                // the gateway was gone for an intent. The title stays
                // regular from here, renewals included.
                regularOnlyFileIds = Self.regularOnlyFiles(
                    regularOnlyFileIds, leaving: true,
                    requested: attempt.requestedFileId, playing: nextPlan.effectiveMediaFileId)
                SiloDirectDiagnostics.shared.playbackLeftDirect(
                    reason: directDecision.asksForDirect ? .notReady : .engineStopped, classification: classification)
            }
        }
        attempt.clientQualityId = clientQualityId
        attempt.qualityIsServerOwned = serverOwnsQuality
        attempt.bandwidthCapKbps = bandwidthCap

        // The route event allowlist names the seek target
        // `target_source_position_seconds`; `position_seconds` would be
        // dropped.
        holdPendingDecision(
            candidateSession: nextSessionId,
            candidatePlan: nextPlan.planId,
            commitEvent: isSeekReanchor ? "seek_reanchored" : nil,
            commitAttributes: isSeekReanchor ? ["target_source_position_seconds": String(target)] : [:]
        )
        activeProtocolV3 = attempt
        adoptSession(nextSession)
        return Self.preparedPlayback(from: attempt, detail: watchDetail, version: nextVersion, session: nextSession)
    }

    private func sendReplan(_ request: PlaybackV3ReplanRequest, sessionId: String) async throws -> PlaybackV3DecisionResponse {
        #if DEBUG
        if let debugReplanServer { return try await debugReplanServer.replan(request) }
        #endif
        return try await playbackAPI.replanPlaybackV3(sessionId: sessionId, request: request)
    }

    /// True when a re-anchor's plan keeps the route and intent of the plan
    /// it moved.
    private static func keepsRoute(of current: PlaybackV3Plan, in next: PlaybackV3Plan) -> Bool {
        next.delivery == current.delivery
            && next.effectiveRecipe == current.effectiveRecipe
            && next.selectedTracks == current.selectedTracks
            && next.transformations == current.transformations
            && next.appliedQuirks == current.appliedQuirks
            && next.runtimeCorrections == current.runtimeCorrections
    }

    /// The tracks a replan asks for. A seek re-anchor keeps the plan's
    /// tracks. Otherwise a valid audio index replaces the plan's audio, and
    /// the subtitle only changes for a subtitle change, where a missing or
    /// negative index turns subtitles off.
    private func requestedTracks(
        for attempt: SiloAttempt,
        keepingPlanTracks: Bool,
        classification: String,
        audioIndex: Int?,
        subtitleIndex: Int?
    ) -> PlaybackV3SelectedTracks {
        let planTracks = attempt.plan.selectedTracks
        if keepingPlanTracks { return planTracks }
        let fileId = attempt.plan.effectiveMediaFileId
        let identity = { (kind: String, index: Int?) -> PlaybackV3TrackIdentity? in
            guard let index, index >= 0 else { return nil }
            return PlaybackV3TrackIdentity(id: Self.trackIdentifier(fileId: fileId, kind: kind, index: index), index: index)
        }
        let subtitle = classification == "subtitle_track_changed"
            ? identity("subtitle", subtitleIndex)
            : planTracks.subtitle
        return PlaybackV3SelectedTracks(audio: identity("audio", audioIndex) ?? planTracks.audio, subtitle: subtitle)
    }

    /// Ends a replan that can't carry on: retires the session it allocated
    /// (the live one only with `closesLiveSession`), records the terminal route event and
    /// hands back the failure to throw.
    @discardableResult
    private func endReplan(
        _ attempt: SiloAttempt,
        sessionId liveSessionId: String,
        retiring allocated: String? = nil,
        retireReason: String? = nil,
        closesLiveSession: Bool = false,
        reason: String,
        message: String
    ) async -> PlaybackV3TerminalFailure {
        if let allocated, let retireReason, allocated != liveSessionId {
            await retireAbandonedSession(allocated, reason: retireReason)
        } else if closesLiveSession, let retireReason, sessionId == liveSessionId {
            // The server has moved the live session to a file that can't be
            // played here. It ends without a position, which would be saved
            // against that file; the last report before the replan stands.
            sessionId = nil
            currentSession = nil
            activeProtocolV3 = nil
            await retireAbandonedSession(liveSessionId, reason: retireReason, withoutPosition: true)
        }
        await emitProtocolV3Terminal(active: attempt, sessionId: liveSessionId, reason: reason, message: message)
        return Self.unrecoverable(reason, message)
    }

    /// False once the task is cancelled, the session has changed or a newer
    /// attempt has replaced the one `stamp` names.
    private func isStillCurrent(_ stamp: AttemptStamp, sessionId expected: String) -> Bool {
        guard !Task.isCancelled, sessionId == expected, currentSession?.sessionId == expected else { return false }
        return activeProtocolV3?.stamp == stamp
    }

    /// Retires a session that an overtaken replan allocated, unless it's the
    /// one still in use.
    private func retireSupersededAllocation(_ decision: PlaybackV3DecisionValidation) {
        let allocated: String? = switch decision {
        case .playable(_, let id): id
        case .incompatible(let id): id
        case .terminal: nil
        }
        if let allocated, allocated != sessionId {
            stopStaleSession(allocated)
        }
    }
}
