import Foundation
import OSLog

extension PlaybackSessionBridge {
    // MARK: - Protocol V3 start

    func startProtocolV3(
        watchDetail: WatchDetail,
        selectedVersion: FileVersion,
        profileId: String,
        qualityPreference: String?,
        bandwidthCapKbps: Int?,
        startPosition: Double?,
        audioTrackIndex: Int?,
        subtitleTrackIndex: Int?,
        subtitleCombinedIndex: Int? = nil,
        movieLimit: MoviePlaybackLimit? = nil
    ) async throws -> PreparedPlayback {
        let combinedIndex = subtitleCombinedIndex ?? subtitleTrackIndex.flatMap {
            ApplePlaybackV3PlanAdapter.serverCombinedSubtitleIndex(ffmpegStreamIndex: $0, in: selectedVersion)
        }
        let accepted = try await requestStartPlan(
            detail: watchDetail,
            version: selectedVersion,
            profileId: profileId,
            quality: qualityPreference,
            bandwidthCapKbps: bandwidthCapKbps,
            startPosition: startPosition,
            audioIndex: audioTrackIndex,
            subtitleCombinedIndex: combinedIndex,
            movieLimit: movieLimit
        )

        holdPendingDecision(candidateSession: accepted.sessionId, candidatePlan: accepted.attempt.plan.planId)
        activeProtocolV3 = accepted.attempt
        protocolV3FirstFramePlanIds.removeAll()
        adoptSession(accepted.session)
        let plan = accepted.attempt.plan
        logger.info("Protocol V3 plan selected id=\(plan.planId, privacy: .public) delivery=\(plan.delivery, privacy: .public)")
        return Self.preparedPlayback(
            from: accepted.attempt,
            detail: watchDetail,
            version: accepted.version,
            session: accepted.session
        )
    }

    /// Asks Silo for a starting plan and checks Vivid can play it. Every
    /// path out that doesn't hand the plan back retires the session the
    /// server allocated.
    ///
    /// With `airPlayReceiverServerURL` (iPhone and iPad) the attempt is for
    /// an AirPlay receiver instead: it declares the receiver's capabilities
    /// and no header-authenticated media, so Silo signs the plan's URLs with
    /// a session-scoped stream reference, and the plan is checked as one the
    /// receiver can fetch by itself.
    func requestStartPlan(
        detail: WatchDetail,
        version: FileVersion,
        profileId: String,
        quality: String?,
        bandwidthCapKbps: Int?,
        startPosition: Double?,
        audioIndex: Int?,
        subtitleCombinedIndex: Int?,
        movieLimit: MoviePlaybackLimit? = nil,
        airPlayReceiverServerURL: String? = nil
    ) async throws -> AcceptedStart {
        let capability = try await PlaybackV3CapabilityGate.shared.requireNeutralProtocolV3()
        #if os(iOS)
        let receiverServerURL = airPlayReceiverServerURL
        #else
        let receiverServerURL: String? = nil
        #endif
        // Optional. A server that never advertises authorised media origins
        // isn't sent the token, and the attempt stays on the API origin. A
        // receiver attempt never asks: it only applies to header-authenticated
        // media. Nor does a start on a server whose proxy already failed on
        // this device while its API origin played.
        let skipsProxyOrigins = receiverServerURL == nil && capability.authorizedMediaOrigins
            ? await PlaybackV3CapabilityGate.shared.skipsProxyOrigins()
            : false
        let asksForMediaOrigins = receiverServerURL == nil && capability.authorizedMediaOrigins && !skipsProxyOrigins

        #if os(iOS)
        let snapshot = receiverServerURL == nil
            ? ApplePlaybackV3Capabilities.snapshot() : SiloAirPlayReceiver.snapshot()
        let clientFeatures = receiverServerURL == nil
            ? ApplePlaybackV3Capabilities.startFeatures(authorizedMediaOrigins: asksForMediaOrigins)
            : SiloAirPlayReceiver.startFeatures
        #else
        let snapshot = ApplePlaybackV3Capabilities.snapshot()
        let clientFeatures = ApplePlaybackV3Capabilities.startFeatures(authorizedMediaOrigins: asksForMediaOrigins)
        #endif
        cmpLog("[CMP-OUTPUT] phase=start \(snapshot.outputDiagnosticsLogFields)")
        // Settled once, before the request is built, so the network retry
        // below repeats the same body. An AirPlay receiver fetches its own
        // stream and can't reach this device's gateway, so it never asks.
        let mayAsk = Self.mayAskForDirectPath(
            bridgeAllows: allowsDirectTransport,
            isAirPlayReceiver: receiverServerURL != nil,
            provider: MediaServerProvider.active
        )
        let directGateway = mayAsk && !regularOnlyFileIds.contains(version.fileId)
            ? await readyDirectGateway(profileId: profileId) : nil
        let fileId = version.fileId
        // A title a phone started here plays exactly what Silo set aside.
        // Live's preview can be starting one of its own as that comes in.
        let reservedAttemptId = leavesNoTrace ? nil : try SiloReservedStart.shared.take(contentID: detail.contentId, fileID: fileId)
        let playbackAttemptId = reservedAttemptId ?? "apple:\(UUID().uuidString.lowercased())"
        let audio = audioIndex.flatMap { $0 < 0 ? nil : $0 }
        let request = PlaybackV3StartRequest(
            protocolVersion: PlaybackProtocolV3.version,
            clientFeatures: clientFeatures,
            fileId: fileId,
            profileId: profileId,
            playbackAttemptId: playbackAttemptId,
            qualityPreference: serverQualityPreference(quality),
            subtitleFidelityPreference: "preserve",
            // Silo then saves no place, history or scrobble from the session,
            // even if it only expires. It turns such a start down without a
            // position. A replan keeps what its session started with.
            progressPersistence: leavesNoTrace ? PlaybackProtocolV3.ProgressPersistence.client : nil,
            startPosition: reservedAttemptId == nil && !leavesNoTrace ? startPosition : startPosition ?? 0,
            audioTrackId: audio.map { Self.trackIdentifier(fileId: fileId, kind: "audio", index: $0) },
            audioTrackIndex: audio,
            subtitleTrackId: subtitleCombinedIndex.flatMap {
                $0 < 0 ? nil : Self.trackIdentifier(fileId: fileId, kind: "subtitle", index: $0)
            },
            subtitleTrackIndex: subtitleCombinedIndex,
            metered: false,
            bandwidthEstimateKbps: nil,
            bandwidthCapKbps: bandwidthCapKbps,
            clientCapabilities: snapshot.capabilities,
            clientPlaybackContext: snapshot.context,
            mediaTransport: Self.requestedMediaTransport(direct: directGateway != nil),
            allowAlternateVersions: reservedAttemptId == nil ? nil : false
        )

        logger.info("Starting protocol V3 attempt=\(playbackAttemptId, privacy: .public) fileId=\(fileId, privacy: .public)")
        // The caller cancels this task when an autoplay start times out and
        // when the player closes. The POST allocates a server session, so it
        // runs shielded from cancellation, and anything it allocated after
        // the caller left is retired rather than left for the server's idle
        // timeout.
        let api = playbackAPI
        let response = try await PlaybackCancellationShield.run {
            do {
                return try await api.startPlaybackV3(request: request)
            } catch HTTPError.network {
                // One more try with the identical request and
                // playback_attempt_id, so an unclear first answer can't
                // create a second logical attempt. It stays inside the shield
                // so the reclaim below sees how it really ended.
                return try await api.startPlaybackV3(request: request)
            }
        } reclaim: { [self] abandoned in
            if let leftover = Self.allocatedSessionId(in: abandoned) {
                await retireAbandonedSession(leftover, reason: "cancelled_start")
            }
        }

        let plan: PlaybackV3Plan
        let allocated: String
        switch response.validatedForApple() {
        case .terminal(let terminal):
            // A reserved attempt can't be asked for twice, so it fails here.
            if skipsProxyOrigins, reservedAttemptId == nil, terminal.reason == Self.routingPolicyUnsatisfiedReason {
                // The server routes this media only through a proxy, so ask
                // for proxy origins after all. Cleared first, so this happens
                // once.
                await PlaybackV3CapabilityGate.shared.clearProxyOriginFailure()
                return try await requestStartPlan(
                    detail: detail,
                    version: version,
                    profileId: profileId,
                    quality: quality,
                    bandwidthCapKbps: bandwidthCapKbps,
                    startPosition: startPosition,
                    audioIndex: audioIndex,
                    subtitleCombinedIndex: subtitleCombinedIndex,
                    movieLimit: movieLimit,
                    airPlayReceiverServerURL: airPlayReceiverServerURL
                )
            }
            Task {
                await Self.reportTerminalStart(playbackAttemptId: playbackAttemptId, snapshot: snapshot, terminal: terminal)
            }
            throw PlaybackV3TerminalFailure(reason: terminal.reason, message: terminal.message, retryable: terminal.retryable)
        case .incompatible(let leftover):
            if let leftover {
                await retireAbandonedSession(leftover, reason: "incompatible_start_response")
            }
            throw Self.unrecoverable("invalid_playback_plan", "The server returned an incompatible protocol V3 playback plan.")
        case .playable(let playablePlan, let sessionId):
            plan = playablePlan
            allocated = sessionId
        }

        guard Self.carriesHeaderMedia(response) else {
            await retireAbandonedSession(allocated, reason: "start_without_header_authenticated_media")
            throw Self.unrecoverable(
                "server_upgrade_required",
                "This server did not honor authenticated media transport for the playback plan."
            )
        }
        let receiverStream: AirPlayReceiverStream?
        /// The plan as the bridge keeps it. A receiver plan's signed stream
        /// references stay only in `receiverStream`.
        let storedPlan: PlaybackV3Plan
        do {
            #if os(iOS)
            if let receiverServerURL {
                // Only the v2 delivery routes take the stream reference
                // without headers.
                guard let apiBase = SiloAirPlayReceiver.apiBase(
                    serverURL: receiverServerURL,
                    nativeApiMajor: plan.nativeApiMajor
                ) else { throw SiloAirPlayReceiverError.unsupportedAPIBase }
                receiverStream = try SiloAirPlayReceiver.receiverStream(plan: plan, sessionId: allocated, apiBase: apiBase)
                storedPlan = try Self.planWithoutStreamReferences(plan)
            } else {
                try ApplePlaybackV3PlanAdapter.validate(plan)
                receiverStream = nil
                storedPlan = plan
            }
            #else
            try ApplePlaybackV3PlanAdapter.validate(plan)
            receiverStream = nil
            storedPlan = plan
            #endif
        } catch {
            await retireAbandonedSession(
                allocated,
                reason: receiverServerURL == nil ? "unexecutable_start_plan" : "unexecutable_airplay_receiver_plan"
            )
            throw error
        }
        guard let effective = detail.versions.first(where: { $0.fileId == plan.effectiveMediaFileId }),
              movieLimit?.allows(contentId: detail.contentId, version: effective) != false else {
            await retireAbandonedSession(allocated, reason: "start_effective_file_unavailable")
            throw Self.unrecoverable(
                "effective_file_unavailable",
                "The server selected a media version that is not present in the item response."
            )
        }
        guard !Self.leavesEdition(of: version.fileId, for: effective.fileId, in: detail.versions) else {
            await retireAbandonedSession(allocated, reason: "start_other_edition_selected")
            throw OtherEditionSelected(version: effective)
        }

        // A replacement session for a title on the regular path keeps it for
        // the file Silo chose this time too, so a later renewal of that file
        // stays regular.
        regularOnlyFileIds = Self.regularOnlyFiles(
            regularOnlyFileIds, leaving: false, requested: fileId, playing: plan.effectiveMediaFileId)

        // The server owns plan keys; the client only repeats them back.
        let key = plan.planAttemptKey
        let directUse = Self.directUse(asked: directGateway, plan: storedPlan, current: .notAsked)
        if receiverServerURL == nil, allowsDirectTransport {
            SiloDirectDiagnostics.shared.playbackStarted(requested: directGateway != nil, plan: plan.mediaTransport)
        }
        let attempt = SiloAttempt(
            playbackAttemptId: playbackAttemptId,
            planAttemptId: Self.newPlanAttemptId(),
            planAttemptKey: key,
            triedPlanKeys: [key],
            attemptCount: 1,
            clientQualityId: ApplePlaybackQuality.protocolV3QualityId(quality),
            qualityIsServerOwned: false,
            bandwidthCapKbps: bandwidthCapKbps,
            snapshot: snapshot,
            serverFeatures: response.serverFeatures,
            // Only when Vivid asked and the server both advertises and honours
            // it. Otherwise the plan's media URLs have to stay relative to the
            // API, and are checked that way.
            negotiatedAuthorizedMediaOrigins: asksForMediaOrigins
                && response.serverFeatures.contains(PlaybackProtocolV3.authorizedMediaOriginsFeature),
            plan: storedPlan,
            direct: directUse,
            requestedFileId: fileId,
            movieLimit: movieLimit
        )
        let session = ApplePlaybackV3PlanAdapter.playbackSession(
            plan: storedPlan,
            sessionId: allocated,
            selectedVersion: effective,
            serverFeatures: response.serverFeatures
        )
        return AcceptedStart(
            attempt: attempt,
            sessionId: allocated,
            version: effective,
            session: session,
            receiverStream: receiverStream
        )
    }
}
