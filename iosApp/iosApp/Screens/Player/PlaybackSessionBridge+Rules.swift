import Foundation
import OSLog

// MARK: - Rules

extension PlaybackSessionBridge {
    /// Whether the request's track indexes name tracks of the chosen file.
    /// On Emby and Jellyfin a reload says which file they were read from,
    /// since a quality change names no file and can choose another one.
    /// Silo's rule only looks at the file asked for.
    static func trackIndexesApply(_ request: StartRequest, to fileId: Int, isSilo: Bool) -> Bool {
        let source = isSilo ? request.preferredFileId : request.trackSourceFileId ?? request.preferredFileId
        return source == nil || source == fileId
    }

    /// The audio a start asks for: the request's own track when its index
    /// applies, else the viewing's language, the series' and Settings'.
    static func startingAudioOrdinal(
        for request: StartRequest, version: FileVersion, seriesId: String?, settingsLanguage: String,
        indexesApply: Bool
    ) -> Int? {
        let tracks = version.audioTracks ?? []
        return VividInitialAudioPreference.selectedOrdinal(
            manual: indexesApply ? request.preferredAudioTrackIndex : nil,
            tracks: tracks,
            preferredLanguage: VividInitialAudioPreference.preferredLanguage(
                viewing: VividInitialAudioPreference.carriedLanguage(
                    request.viewingAudioLanguage, from: request.viewingAudioSource,
                    contentId: request.contentId, seriesId: seriesId
                ) ?? seriesId.flatMap { request.seriesAudio[$0] },
                settings: settingsLanguage,
                tracks: tracks
            )
        )
    }

    /// Works out "Auto" before the first V3 request. Otherwise the player
    /// would only apply these rules after opening the file, and could show a
    /// default or forced track while the server's plan still had subtitles
    /// off.
    static func initialProtocolV3SubtitleIntent(
        version: FileVersion,
        explicitFFmpegIndex: Int?,
        explicitCombinedIndex: Int?,
        preferredLanguage: String?,
        additionalPreferredLanguages: [String] = [],
        mode: SubtitleMode?,
        showForced: Bool,
        forcedOnly: Bool = false,
        preferAccessibilityTracks: Bool = false,
        disableWhenNoLanguageMatch: Bool = false,
        trackSignature: SubtitleTrackSignature?,
        currentAudioLanguage: String?
    ) -> InitialProtocolV3SubtitleIntent {
        let subtitlesOff = InitialProtocolV3SubtitleIntent(ffmpegStreamIndex: nil, combinedIndex: nil)
        func nonNegative(_ index: Int?) -> Int? { index.flatMap { $0 < 0 ? nil : $0 } }

        if let explicitCombinedIndex {
            return InitialProtocolV3SubtitleIntent(
                ffmpegStreamIndex: nonNegative(explicitFFmpegIndex),
                combinedIndex: nonNegative(explicitCombinedIndex)
            )
        }
        if let explicitFFmpegIndex {
            if explicitFFmpegIndex < 0 { return subtitlesOff }
            let combined = ApplePlaybackV3PlanAdapter.serverCombinedSubtitleIndex(ffmpegStreamIndex: explicitFFmpegIndex, in: version)
            return InitialProtocolV3SubtitleIntent(ffmpegStreamIndex: explicitFFmpegIndex, combinedIndex: combined)
        }

        let tracks = SubtitleTrackCandidates.playerTracks(from: version.subtitleTracks ?? [])
        let decision = SubtitleAutoResolver.resolve(.init(
            preferredLanguage: preferredLanguage,
            additionalPreferredLanguages: additionalPreferredLanguages,
            mode: mode,
            showForced: showForced,
            forcedOnly: forcedOnly,
            preferAccessibilityTracks: preferAccessibilityTracks,
            disableWhenNoLanguageMatch: disableWhenNoLanguageMatch,
            trackSignature: trackSignature,
            availableSubtitles: tracks,
            currentAudioLanguage: currentAudioLanguage
        ))
        let chosen: PlayerTrack? = switch decision {
        case .select(let track): track
        case .disable: nil
        // Left alone, the player's demuxer keeps the media's default track,
        // and the sidecar route also promotes a forced one, so that choice is
        // written into the plan from the start.
        case .noChange: tracks.first(where: { $0.isDefault }) ?? tracks.first(where: { $0.isForced })
        }
        guard let chosen else { return subtitlesOff }
        return InitialProtocolV3SubtitleIntent(
            ffmpegStreamIndex: chosen.ffIndex,
            combinedIndex: ApplePlaybackV3PlanAdapter.serverCombinedSubtitleIndex(for: chosen, in: version)
        )
    }

    /// The session a start or replan decision allocated, if any. A terminal
    /// answer allocates nothing; both a playable and an incompatible plan
    /// can come with a live session that needs retiring.
    static func allocatedSessionId(in response: PlaybackV3DecisionResponse) -> String? {
        let decision = response.validatedForApple()
        if case .playable(_, let id) = decision { return id }
        if case .incompatible(let id) = decision { return id }
        return nil
    }

    /// Failures about the media or the device rather than how it travels:
    /// the same plan through another origin would fail the same way.
    static let proxyIndependentFailureClassifications: Set<String> = [
        "decoder_error",
        "unsupported_stream",
        "subtitle_embedded_failed",
        "authentication",
        PlaybackErrorKind.dolbyVisionRequiresHardware.rawValue,
        PlaybackErrorKind.demuxedAudioLiveUnsupported.rawValue,
        PlaybackErrorKind.audioBridgeProducedNoOutput.rawValue,
        PlaybackErrorKind.audioTrackSwitchFailed.rawValue,
        PlaybackErrorKind.audioSessionUnavailable.rawValue,
        PlaybackErrorKind.sourceRateLimited.rawValue,
    ]

    /// Whether a failure-recovery replan should first ask for the failed plan
    /// again through the API origin: only for a plan Silo served from a proxy
    /// origin (the one case it hands out an absolute stream URL), once per
    /// plan, and not for a failure another origin can't fix.
    static func retriesProxyPlanOnAPIOrigin(
        streamURL: String,
        negotiatedAuthorizedMediaOrigins: Bool,
        classification: String,
        alreadyRetried: Bool
    ) -> Bool {
        guard negotiatedAuthorizedMediaOrigins, !alreadyRetried,
              !proxyIndependentFailureClassifications.contains(classification) else { return false }
        return isAbsoluteHTTPStreamURL(streamURL)
    }

    /// Silo's terminal reason when its routing policy leaves no route.
    static let routingPolicyUnsatisfiedReason = "routing_policy_unsatisfied"

    /// Silo hands out an absolute stream URL only for a proxy origin.
    static func isAbsoluteHTTPStreamURL(_ streamURL: String) -> Bool {
        let url = streamURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return url.hasPrefix("https://") || url.hasPrefix("http://")
    }

    /// The plan keys a replan asks the server to skip. A seek re-anchor
    /// stays on the current plan, a new intent starts the ladder over, a
    /// failure rules out every key tried so far, and an API-origin retry
    /// leaves the failed key out so the server can serve that same plan.
    /// Leaving Silo's direct path is the same kind of same-plan retry and
    /// is passed as `retriesOnAPIOrigin` too.
    static func excludedPlanKeys(
        tried: [String],
        current: String,
        isSeekReanchor: Bool,
        restartsLadder: Bool,
        retriesOnAPIOrigin: Bool
    ) -> [String] {
        if isSeekReanchor { return tried }
        if restartsLadder { return [] }
        if retriesOnAPIOrigin { return Set(tried).subtracting([current]).sorted() }
        return Set(tried + [current]).sorted()
    }

    /// The ladder after a replan that moved to `nextKey`. An API-origin retry
    /// the server answered with the same plan isn't a new rung, so it costs
    /// no attempt; one it answered with another plan still counts the failed
    /// key as tried.
    static func ladderAfterReplan(
        excluded: [String],
        failedKey: String,
        nextKey: String,
        attemptCount: Int,
        restartsLadder: Bool,
        retriesOnAPIOrigin: Bool
    ) -> (tried: [String], attemptCount: Int, keptPlanOnRetry: Bool) {
        let keptPlanOnRetry = retriesOnAPIOrigin && nextKey == failedKey
        var tried = excluded
        if retriesOnAPIOrigin, !keptPlanOnRetry, !tried.contains(failedKey) {
            tried.append(failedKey)
        }
        if !tried.contains(nextKey) { tried.append(nextKey) }
        let count = restartsLadder ? 1 : (keptPlanOnRetry ? attemptCount : attemptCount + 1)
        return (tried, count, keptPlanOnRetry)
    }

    /// The protocol operation for a failure or intent classification. A
    /// track or quality change is an intent, not a failure, and sends no
    /// `failure` block.
    ///
    /// This version is older than `output_change_v1` and leaves an output
    /// route change on `failure_recovery`. Use the `serverFeatures` version
    /// where possible: only it can tell whether the server offers the intent
    /// operation.
    static func replanOperation(forClassification classification: String) -> String {
        if classification == "quality_changed" {
            return PlaybackProtocolV3.ReplanOperation.qualityChange
        }
        if ["audio_track_changed", "subtitle_track_changed"].contains(classification) {
            return PlaybackProtocolV3.ReplanOperation.trackChange
        }
        return PlaybackProtocolV3.ReplanOperation.failureRecovery
    }

    /// A new output route is an intent, not a failed recipe: the device
    /// never turned the plan down, the display it was chosen for changed.
    /// `output_change` says exactly that and keeps the previous route
    /// eligible, where `failure_recovery` rules out the current plan key and
    /// forces another route even if the new output could still play it.
    ///
    /// Only a server advertising `output_change_v1` has the operation; an
    /// older one refuses it, so `failure_recovery` remains the fallback.
    static func replanOperation(
        forClassification classification: String,
        serverFeatures: [String]
    ) -> String {
        let offersOutputChange = serverFeatures.contains(PlaybackProtocolV3.outputChangeFeature)
        guard classification == "output_route_changed", offersOutputChange else {
            return replanOperation(forClassification: classification)
        }
        return PlaybackProtocolV3.ReplanOperation.outputChange
    }

    /// AVAudioSession posts route changes for settings the player makes
    /// itself, such as choosing a multichannel layout. A V3 route replan is
    /// only called for when the output the plan was chosen for really
    /// changed.
    static func isMaterialOutputRouteChange(
        activeOutputContextId: String?,
        observedOutputContextId: String?
    ) -> Bool {
        observedOutputContextId != activeOutputContextId
    }

    static func supportsNeutralProtocolV3(_ capability: PlaybackV3CapabilityResponse) -> Bool {
        guard capability.enabled, capability.protocolVersions.contains(PlaybackProtocolV3.version) else { return false }
        let requiredFeatures = [PlaybackProtocolV3.planFeature, PlaybackProtocolV3.neutralContractFeature]
        guard requiredFeatures.allSatisfy({ capability.features.contains($0) }) else { return false }
        return capability.nativeApiMajor == 2
            || capability.features.contains(PlaybackProtocolV3.headerAuthenticatedMediaFeature)
    }

    /// A server without the capability route answers 404 or 405.
    static func isMissingProtocolV3Capability(_ error: Error) -> Bool {
        guard case .http(let status, _)? = error as? HTTPError else { return false }
        return [404, 405].contains(status)
    }

    /// A decision can only be used if its media stays header-authenticated:
    /// native API 2 always does, and older servers have to say so.
    static func carriesHeaderMedia(_ response: PlaybackV3DecisionResponse) -> Bool {
        if response.nativeApiMajor == 2 { return true }
        return response.serverFeatures.contains(PlaybackProtocolV3.headerAuthenticatedMediaFeature)
    }

    static func terminalStartRouteEvent(
        playbackAttemptId: String,
        snapshot: ApplePlaybackV3CapabilitySnapshot,
        terminal: PlaybackV3Terminal
    ) -> PlaybackV3RouteEvent {
        // A start that ended before any session or plan existed names only
        // the attempt and the output.
        PlaybackV3RouteEvent(
            protocolVersion: PlaybackProtocolV3.version,
            playbackAttemptId: playbackAttemptId,
            sessionId: nil,
            planId: nil,
            planAttemptId: nil,
            planAttemptKey: nil,
            event: "terminal",
            failureClassification: nil,
            fallbackReason: terminal.reason,
            appliedQuirkIds: [],
            quirkRegistryRevision: nil,
            outputContextId: snapshot.outputContextId,
            diagnostics: ["error_cause": String(terminal.message.prefix(256))]
        )
    }

    static func reportTerminalStart(
        playbackAttemptId: String,
        snapshot: ApplePlaybackV3CapabilitySnapshot,
        terminal: PlaybackV3Terminal
    ) async {
        let event = terminalStartRouteEvent(playbackAttemptId: playbackAttemptId, snapshot: snapshot, terminal: terminal)
        do {
            try await VividAPI.shared.reportPlaybackRouteEventV3(event)
        } catch {
            playbackLog.warning(
                "Protocol V3 terminal-start route event failed: \(MediaLogRedactor.sanitize(error), privacy: .public)"
            )
        }
    }

    /// The `failure` block a replan sends: none for an intent or a seek
    /// re-anchor (the server turns down an `output_change` that has one),
    /// otherwise the classification and the message's first 512 characters.
    static func replanFailure(
        operation: String,
        classification: String,
        message: String
    ) -> PlaybackV3Failure? {
        let operationsWithoutFailure: Set<String> = [
            PlaybackProtocolV3.ReplanOperation.trackChange,
            PlaybackProtocolV3.ReplanOperation.qualityChange,
            PlaybackProtocolV3.ReplanOperation.outputChange,
            PlaybackProtocolV3.ReplanOperation.seekReanchor,
        ]
        if operationsWithoutFailure.contains(operation) { return nil }
        return PlaybackV3Failure(classification: classification, message: String(message.prefix(512)), decoderName: nil)
    }

    /// A rolled-back candidate is only retired when nothing else still owns
    /// it: neither the committed session it replaced, nor a decision about to
    /// hold the same session again (a replan of a start that never committed
    /// reuses the start's session).
    static func shouldRetireRolledBackCandidate(
        candidateSessionId: String,
        priorSessionId: String?,
        retainingSessionId: String?
    ) -> Bool {
        ![priorSessionId, retainingSessionId].contains(candidateSessionId)
    }

    /// Seconds as whole, non-negative milliseconds for the
    /// `playback.position_ms` diagnostics attribute. Infinite, NaN and
    /// negative values give zero.
    static func diagnosticsPositionMilliseconds(_ position: Double) -> Int {
        guard position.isFinite, position > 0 else { return 0 }
        let milliseconds = (position * 1000).rounded()
        return milliseconds < Double(Int.max) ? Int(milliseconds) : Int.max
    }

    /// How Silo answers for a session it no longer has: a 404 carrying the
    /// `playback_session_not_found` code, or that message in its body.
    static func isPlaybackSessionMissing(_ error: Error) -> Bool {
        guard let httpError = error as? HTTPError, case .http(404, let body) = httpError else { return false }
        if httpError.serverErrorCode == "playback_session_not_found" { return true }
        return body?.contains("Playback session not found") == true
    }

    /// How Silo answers for a session it ended for good: a `410` carrying
    /// `playback_session_paused_timeout` or `playback_session_ended`, on
    /// progress, replan and the control ticket alike. Any other `410` (an
    /// upgrade notice, an unsupported source) isn't a session end.
    static func playbackSessionEnd(_ error: Error) -> SiloPlaybackSessionEnd? {
        guard let httpError = error as? HTTPError, case .http(410, _) = httpError,
              let code = httpError.serverErrorCode,
              let reason = SiloPlaybackSessionEnd.Reason(rawValue: code) else { return nil }
        let message = httpError.serverMessage?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SiloPlaybackSessionEnd(reason: reason, serverMessage: message?.isEmpty == false ? message : nil)
    }

    /// The version that best fits the preferred quality. The server filters
    /// for compatibility using the capability snapshot and may answer with a
    /// different `effective_media_file_id`; this only picks the version the
    /// request names. In order: the highest-ranked version within the
    /// preferred quality, then the one used last, then the highest-ranked.
    /// The higher bitrate wins between versions of the same rank.
    static func selectVersion(
        from versions: [FileVersion],
        lastFileId: Int?,
        preferredQuality: String?
    ) -> FileVersion {
        let ranked = versions.enumerated().map { (index: $0.offset, version: $0.element, rank: rank($0.element, for: preferredQuality)) }
        let byRank = ranked.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank > rhs.rank }
            let (left, right) = (lhs.version.bitrate ?? 0, rhs.version.bitrate ?? 0)
            return left != right ? left > right : lhs.index < rhs.index
        }.map(\.version)
        if let preferredQuality, let fit = byRank.first(where: { fits($0.resolution, within: preferredQuality) }) {
            return fit
        }
        if let lastFileId, let previous = versions.first(where: { $0.fileId == lastFileId }) {
            return previous
        }
        return byRank.first ?? versions[0]
    }

    /// The quality an attempt keeps from its start. On Silo v2 the menu marks
    /// Original from the request alone, so one that only stood in for Auto
    /// is kept as Auto there.
    static func startedQualityId(_ quality: String?, standsInForAuto: Bool, isSiloV2: Bool) -> String {
        isSiloV2 && standsInForAuto ? ApplePlaybackQuality.autoId : ApplePlaybackQuality.protocolV3QualityId(quality)
    }

    /// The `PreparedPlayback` handed to the player for an attempt's plan.
    static func preparedPlayback(
        from attempt: SiloAttempt,
        detail: WatchDetail,
        version: FileVersion,
        session: PlaybackSessionResponse
    ) -> PreparedPlayback {
        let activeQuality = ApplePlaybackQuality.activeProtocolV3QualityId(
            requestedQualityId: attempt.clientQualityId,
            availableQualities: attempt.plan.availableQualities,
            isSiloV2: attempt.plan.nativeApiMajor == 2
        )
        let planPart = PreparedPlaybackV3(
            playbackAttemptId: attempt.playbackAttemptId,
            planAttemptId: attempt.planAttemptId,
            planAttemptKey: attempt.planAttemptKey,
            outputContextId: attempt.snapshot.outputContextId,
            serverFeatures: attempt.serverFeatures,
            negotiatedAuthorizedMediaOrigins: attempt.negotiatedAuthorizedMediaOrigins,
            plan: attempt.plan,
            directGateway: attempt.direct.gateway
        )
        return PreparedPlayback(
            watchDetail: detail,
            selectedVersion: version,
            session: session,
            activeQualityId: activeQuality,
            bandwidthCap: .inEffect(attempt.bandwidthCapKbps),
            protocolV3: planPart
        )
    }

    private static func rank(_ version: FileVersion, for preferredQuality: String?) -> Int {
        let cap = preferredQuality == ApplePlaybackQuality.originalId ? nil : preferredQuality
        return DetailVersionSelection.score(version, preferenceTier: cap.map { DetailVersionSelection.resolutionTier($0) })
    }

    /// Whether a resolution is known and no higher than the preference.
    /// Original accepts any known resolution.
    private static func fits(_ resolution: String?, within preferredQuality: String) -> Bool {
        let tier = DetailVersionSelection.resolutionTier(resolution)
        guard tier > 0 else { return false }
        return preferredQuality == ApplePlaybackQuality.originalId || tier <= DetailVersionSelection.resolutionTier(preferredQuality)
    }
}
