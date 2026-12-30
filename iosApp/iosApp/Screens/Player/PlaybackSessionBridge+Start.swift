import Foundation
import OSLog

extension PlaybackSessionBridge {
    func handoffSourceID(for sessionID: String) -> String? {
        if let playback = embyPlayback, playback.playSessionID == sessionID { return playback.sourceID }
        if let playback = jellyfinPlayback, playback.playSessionID == sessionID { return playback.sourceID }
        return nil
    }

    // MARK: - Starting

    func startSession(
        contentId: String,
        preferredFileId: Int? = nil,
        preferredAudioTrackIndex: Int? = nil,
        viewingAudioLanguage: String? = nil,
        preferredSubtitleTrackIndex: Int? = nil,
        preferredProtocolV3SubtitleIndex: Int? = nil,
        initialSubtitlePreferences: InitialProtocolV3SubtitlePreferences? = nil,
        startFromBeginning: Bool,
        resumePosition: Double? = nil,
        allowNearEndResume: Bool = false,
        prefersLastUsedVersion: Bool = false,
        preferredQualityOverride: String? = nil,
        carriedBandwidthCap: CarriedBandwidthCap? = nil,
        serverBurnInSubtitleIndex: Int? = nil
    ) async throws -> PreparedPlayback {
        try await startSession(StartRequest(
            contentId: contentId,
            preferredFileId: preferredFileId,
            preferredAudioTrackIndex: preferredAudioTrackIndex,
            viewingAudioLanguage: viewingAudioLanguage,
            preferredSubtitleTrackIndex: preferredSubtitleTrackIndex,
            preferredProtocolV3SubtitleIndex: preferredProtocolV3SubtitleIndex,
            initialSubtitlePreferences: initialSubtitlePreferences,
            startFromBeginning: startFromBeginning,
            resumePosition: resumePosition,
            allowNearEndResume: allowNearEndResume,
            prefersLastUsedVersion: prefersLastUsedVersion,
            preferredQualityOverride: preferredQualityOverride,
            carriedBandwidthCap: carriedBandwidthCap,
            serverBurnInSubtitleIndex: serverBurnInSubtitleIndex
        ))
    }

    /// Starts the session `request` asks for and makes it the current one.
    /// A start prepared ahead for the same episode (`prepareStart`) is used
    /// when it still applies; either way this start takes it, so it never
    /// outlives the start it was made for.
    func startSession(_ request: StartRequest) async throws -> PreparedPlayback {
        // A newer start or a stop replaces this token, which is how a
        // Jellyfin start still in progress finds out it has lost.
        let attempt = UUID()
        jellyfinStartAttempt = attempt
        beginViewing(request)
        let began = ProcessInfo.processInfo.systemUptime
        let prepared = request.handoff == nil ? await takePreparedStart(for: request.contentId) : nil
        let resolved = try await resolveStart(request, prepared: prepared, attempt: attempt)
        notePreparedStartUse(resolved.preparedUse, since: began)
        var opened = try await open(resolved, for: request, attempt: attempt)
        opened.resumeStepBack = resolved.stepBack
        if case .silo(let plan) = resolved.route,
           Self.startsAtAnotherPlace(than: plan, on: opened.selectedVersion, for: request) {
            opened.resumeStepBack = nil
            opened.isAtAnotherCutsPlace = true
        }
        return opened
    }

    /// Makes the start `resolveStart` worked out the current session.
    private func open(_ resolved: ResolvedStart, for request: StartRequest, attempt: UUID) async throws -> PreparedPlayback {
        switch resolved.route {
        case .server(let metadata, let negotiated):
            switch (metadata, negotiated.playback) {
            case (.jellyfin(let jellyfinMetadata), .jellyfin(let playback)):
                try await adoptJellyfinPlayback(
                    playback, prepared: negotiated.prepared, metadata: jellyfinMetadata, attempt: attempt)
            case (.emby, .emby(let playback)):
                // A cold start ends its PlaybackInfo request on a
                // cancellation check; a prepared answer has no request to.
                try Task.checkCancellation()
                embyPlayback = playback
                adoptSession(negotiated.prepared.session)
            default:
                // `resolveStart` only pairs a server's metadata with its own
                // playback.
                throw CancellationError()
            }
            return negotiated.prepared
        case .silo(let plan):
            // Silo only plays through Protocol V3: `/api/v1/playback/start`
            // turns down every other `protocol_version`, so there's no older
            // path to fall back on. The audio is the viewer's pick or the
            // Settings language chosen above, never the server's remembered one.
            return try await startSilo(plan, for: request)
        }
    }

    /// Works a start out as far as it goes without changing anything, here
    /// or on the server: the item, the file, the tracks and, for Emby and
    /// Jellyfin, the PlaybackInfo answer. Silo's session is allocated by its
    /// start request, so that is left to `startSession`.
    ///
    /// `prepared` is what an earlier call worked out for the same episode.
    /// Its metadata is used as it is; its PlaybackInfo answer only when
    /// this request would negotiate the same thing. `attempt` is the start
    /// this belongs to, nil when it's only being prepared.
    func resolveStart(
        _ request: StartRequest,
        prepared: PreparedStart?,
        attempt: UUID?
    ) async throws -> ResolvedStart {
        let contentId = request.contentId
        let metadata: StartMetadata
        if let prepared {
            metadata = prepared.metadata
        } else {
            // A preparation names nothing: the viewer may never play it.
            if attempt != nil {
                logger.info("Fetching watch detail for \(contentId, privacy: .public)")
            }
            switch MediaServerProvider.active {
            case .silo:
                metadata = .silo(try await VividAPI.shared.watchDetail(contentId: contentId))
            case .emby:
                metadata = .emby(try await EmbyPlayback.loadMetadata(contentID: contentId))
            case .jellyfin:
                metadata = .jellyfin(try await JellyfinPlayback.loadMetadata(contentID: contentId))
            }
        }
        let detail = metadata.detail
        let preferredFileId = request.preferredFileId
        let prefersLastUsedVersion = request.prefersLastUsedVersion
        let preferredQualityOverride = request.preferredQualityOverride
        let initialSubtitlePreferences = request.initialSubtitlePreferences
        logger.info("Got \(detail.versions.count) versions, type=\(detail.type, privacy: .public)")
        if detail.versions.isEmpty {
            throw APIError.httpError(statusCode: 404)
        }

        // An explicit choice made in the player (going back to Auto, say)
        // beats the saved setting.
        let settings = await SavedStartSettings.current()
        let savedQuality = request.mobileDataQuality ?? settings.quality
        let rememberedQuality = prefersLastUsedVersion
            ? normalizedQualityPreference(detail.userData?.lastResolution)
            : nil
        let choice = preferredQualityOverride.map { ApplePlaybackQuality.protocolV3QualityId($0) }
            ?? savedQuality.fallbackMode?.rawValue
        // The quality last played helps pick the file below. It's never the
        // viewer's own quality.
        let ownQuality = choice ?? normalizedQualityPreference(savedQuality.id)
        let quality = choice ?? rememberedQuality ?? ownQuality
        // A carried choice repeats the cap its playback ran with. Only a
        // fresh choice in the player takes its cap from the chosen tier.
        let bitrateCap = AppleQualityAxes.resolvedBitrateCap(
            qualityOverride: preferredQualityOverride,
            carriedCap: request.carriedBandwidthCap,
            fallbackBitrateKbps: savedQuality.bitrateKbps
        )
        let editions = Self.editions(of: detail, for: request)
        let version = initialVersion(
            in: detail,
            offering: Self.offeredVersions(for: request, in: editions),
            preferredFileId: preferredFileId,
            prefersLastUsedVersion: prefersLastUsedVersion,
            preferredQuality: quality
        )
        if attempt != nil { noteResolvedVersion(detail: detail, fileId: version.fileId) }
        // The start may have been given up while the settings were read. Its
        // version is noted first, for a downloaded copy to take over.
        try Task.checkCancellation()
        // A file can disappear between the suggestion and the watch request.
        // Never substitute a different cut for a time-limited choice.
        if let limit = request.movieLimit, !limit.allows(contentId: detail.contentId, version: version) {
            throw APIError.httpError(statusCode: 404)
        }

        // A handoff must never fall through to another version. Emby and
        // Jellyfin derive numeric file IDs from source strings, so verify
        // the original ID as well, before negotiating a stream.
        if let transfer = request.handoff {
            guard transfer.permitsEdition(content: detail.contentId, selected: version.fileId,
                                          available: detail.versions.map(\.fileId), duration: version.duration) else {
                throw APIError.httpError(statusCode: 404)
            }
            switch metadata {
            case .silo:
                guard transfer.sourceID == nil else { throw APIError.httpError(statusCode: 404) }
            case .emby(let item):
                try validateHandoffSource(transfer, item: item.raw, numberID: EmbyAdapter.numberID)
            case .jellyfin(let item):
                try validateHandoffSource(transfer, item: item.raw, numberID: JellyfinAdapter.numberID)
            }
        }

        // The viewer's pick, else the language chosen earlier in this
        // viewing, else Settings > Playback > Audio Language.
        // Manual stream indexes belong to one file. Another edition can use
        // the same indexes for different tracks.
        let isSilo = if case .silo = metadata { true } else { false }
        let matchesFile = Self.trackIndexesApply(request, to: version.fileId, isSilo: isSilo)
        let audioTracks = version.audioTracks ?? []
        let audioOrdinal = Self.startingAudioOrdinal(
            for: request, version: version, seriesId: detail.seriesId,
            settingsLanguage: settings.audioLanguage, indexesApply: matchesFile
        )
        let startingAudioLanguage = audioOrdinal.flatMap { ordinal in
            audioTracks.indices.contains(ordinal) ? audioTracks[ordinal].language : nil
        }

        // Only preferences the caller passes in choose subtitles. A server's
        // remembered subtitle mode or track never does: with no preferences
        // the plan starts without subtitles and the player picks from
        // Settings > Subtitles once the file is open.
        let subtitlePrefs = initialSubtitlePreferences
        let subtitles = Self.initialProtocolV3SubtitleIntent(
            version: version,
            explicitFFmpegIndex: matchesFile ? request.preferredSubtitleTrackIndex : nil,
            explicitCombinedIndex: matchesFile ? request.preferredProtocolV3SubtitleIndex : nil,
            preferredLanguage: subtitlePrefs?.preferredLanguage,
            additionalPreferredLanguages: subtitlePrefs?.additionalPreferredLanguages ?? [],
            mode: subtitlePrefs == nil ? .off : subtitlePrefs?.mode,
            showForced: subtitlePrefs?.showForced ?? false,
            forcedOnly: subtitlePrefs?.forcedOnly ?? false,
            preferAccessibilityTracks: subtitlePrefs?.preferAccessibilityTracks ?? false,
            disableWhenNoLanguageMatch: subtitlePrefs?.disableWhenNoLanguageMatch ?? false,
            trackSignature: subtitlePrefs?.trackSignature,
            currentAudioLanguage: startingAudioLanguage
        )
        // Zero is sent as such: with no position Silo would resume by itself.
        let savedPlace = Self.startsOver(version, for: request, in: editions) ? 0 : resolvedStartPosition(
            request, storedPosition: detail.userData?.positionSeconds,
            storedDuration: detail.userData?.durationSeconds, selectedDuration: version.duration,
            carriesProgress: metadata.carriesProgress
        )
        let stepBack = request.stepsBack ? savedPlace.flatMap { ResumeStepBack(place: $0, in: version) } : nil
        let startAt = stepBack?.start ?? savedPlace
        // Not for a preparation, which names neither the item nor its file.
        if attempt != nil {
            logger.info(
                "Selected version fileId=\(version.fileId, privacy: .public) resolution=\(version.resolution ?? "unknown", privacy: .public) codec=\(version.codecVideo ?? "unknown", privacy: .public) bitrate=\(version.bitrate ?? 0)"
            )
        }

        // The server plans from this quality. An explicit choice in the player
        // goes as it is, not as a rung worked out from the chosen file. So do
        // Auto and Original, which leave the file as it is: its resolution is
        // only a label (Silo calls a 2560x1440 file 1080p), and asking for it
        // would have the server shrink the picture to that size and the
        // player show it as the viewer's quality.
        let sendsQualityAsIs = choice != nil || ownQuality == nil || ownQuality == ApplePlaybackQuality.originalId
        let fileWasChosen = preferredFileId != nil
            || (prefersLastUsedVersion && version.fileId == detail.userData?.resumeFileId)
        let planningQuality = sendsQualityAsIs
            ? ownQuality
            : requestedQualityPreference(preferredQuality: quality, selectedVersion: version, hasManualSelection: fileWasChosen)

        #if DEBUG
        let testProfileId = debugStartProfileId
        #else
        let testProfileId: String? = nil
        #endif
        let activeProfileId = await TokenStore.shared.getProfileId() ?? ""
        let profileId = testProfileId ?? activeProfileId
        if profileId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw PlaybackV3TerminalFailure(
                reason: "profile_required",
                message: "Select a profile before starting playback.",
                retryable: false
            )
        }
        // Emby and Jellyfin only: the server draws a chosen bitmap subtitle
        // into a transcode. Silo's plan and subtitle intent don't use it.
        let burnIn = matchesFile ? ServerSubtitleBurnIn.bitmapStreamIndex(request.serverBurnInSubtitleIndex, in: version) : nil

        let decision = PlaybackStartPreparation.DecisionKey(
            fileId: version.fileId, startPosition: startAt ?? 0, audioOrdinal: audioOrdinal,
            subtitleIndex: subtitles.ffmpegStreamIndex, burnInSubtitleIndex: burnIn,
            quality: planningQuality, bitrateKbps: bitrateCap
        )
        // The PlaybackInfo answer prepared for the same choices stands in for
        // asking again. A different choice only costs the answer: the
        // metadata above is still the prepared one.
        var preparedUse = prepared == nil ? PreparedStartUse.none : .metadata(decisionChange: nil)
        if let prepared, let negotiated = prepared.negotiated {
            if let change = PlaybackStartPreparation.decisionChange(prepared: negotiated.key, wanted: decision) {
                preparedUse = .metadata(decisionChange: change)
            } else {
                return ResolvedStart(route: .server(metadata, negotiated), preparedUse: .decision, stepBack: stepBack)
            }
        }

        switch metadata {
        case .jellyfin(let jellyfinMetadata):
            if let attempt { try validateJellyfinStart(attempt) }
            let (prepared, playback) = try await JellyfinPlayback.prepare(
                metadata: jellyfinMetadata, detail: detail, version: version,
                start: startAt ?? 0, audioOrdinal: audioOrdinal,
                subtitleIndex: subtitles.ffmpegStreamIndex, bitrateKbps: bitrateCap,
                quality: planningQuality, burnInSubtitleIndex: burnIn
            )
            let negotiated = NegotiatedStart(key: decision, prepared: prepared, playback: .jellyfin(playback))
            return ResolvedStart(route: .server(metadata, negotiated), preparedUse: preparedUse, stepBack: stepBack)
        case .emby(let embyMetadata):
            let (prepared, playback) = try await EmbyPlayback.prepare(
                metadata: embyMetadata, detail: detail, version: version,
                start: startAt ?? 0, audioOrdinal: audioOrdinal,
                subtitleIndex: subtitles.ffmpegStreamIndex, bitrateKbps: bitrateCap,
                quality: planningQuality, burnInSubtitleIndex: burnIn
            )
            let negotiated = NegotiatedStart(key: decision, prepared: prepared, playback: .emby(playback))
            return ResolvedStart(route: .server(metadata, negotiated), preparedUse: preparedUse, stepBack: stepBack)
        case .silo:
            return ResolvedStart(
                route: .silo(SiloStartPlan(
                    detail: detail, version: version, profileId: profileId, quality: planningQuality,
                    bitrateKbps: bitrateCap, startPosition: startAt, audioOrdinal: audioOrdinal,
                    subtitleIndex: subtitles.ffmpegStreamIndex, subtitleCombinedIndex: subtitles.combinedIndex
                )),
                preparedUse: preparedUse, stepBack: stepBack
            )
        }
    }

    private func validateHandoffSource(
        _ transfer: DeviceHandoffSnapshot, item: [String: Any], numberID: (String) -> Int
    ) throws {
        let sources = item["MediaSources"] as? [[String: Any]] ?? []
        let ids = sources.compactMap { $0["Id"] as? String }
        guard transfer.permitsNativeSources(ids, numberID: numberID) else {
            throw APIError.httpError(statusCode: 404)
        }
    }

    /// The position if it's finite and not negative, otherwise nil.
    private static func usableResumePosition(_ position: Double?) -> Double? {
        position.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }

    static func editions(of detail: WatchDetail, for request: StartRequest) -> EditionState {
        EditionState(
            versions: detail.versions, userData: detail.userData, remembered: request.rememberedEdition,
            seriesChoice: detail.type == "episode" ? detail.seriesId.flatMap { request.seriesEditions[$0] } : nil
        )
    }

    /// The files a start chooses from: the cut asked for, else the one in
    /// progress, else the one the title opens on. A file asked for by name
    /// is found in any cut, and so are a hand-off's and a time-limited
    /// choice's, which name one. All of them for a title with one cut.
    static func offeredVersions(for request: StartRequest, in editions: EditionState) -> [FileVersion] {
        guard request.handoff == nil, request.movieLimit == nil,
              editions.edition(of: request.preferredFileId) == nil else { return editions.versions }
        if editions.editions.contains(where: { $0.id == request.edition }) { return editions.files(in: request.edition) }
        return editions.files(in: editions.positionEdition ?? editions.opening)
    }

    /// Whether a start begins at 0 because the saved position was made on
    /// another cut, where it's a different scene. A start told where to begin
    /// begins there.
    static func startsOver(_ version: FileVersion, for request: StartRequest, in editions: EditionState) -> Bool {
        request.handoff == nil && request.resumePosition == nil && !editions.holdsPosition(version.fileId)
    }

    /// The version the request asks for: the file asked for, else the one
    /// used last time (when the caller wants that), else the best fit for
    /// the quality preference. Only a part-watched title has a file used
    /// last time.
    private func initialVersion(
        in detail: WatchDetail,
        offering versions: [FileVersion],
        preferredFileId: Int?,
        prefersLastUsedVersion: Bool,
        preferredQuality: String?
    ) -> FileVersion {
        let lastFileId = detail.userData?.resumeFileId
        if let wanted = preferredFileId, let chosen = versions.first(where: { $0.fileId == wanted }) {
            logger.info("Using manually selected version fileId=\(chosen.fileId, privacy: .public)")
            return chosen
        }
        if prefersLastUsedVersion, let lastFileId, let previous = versions.first(where: { $0.fileId == lastFileId }) {
            logger.info("Resuming last-used version fileId=\(previous.fileId, privacy: .public)")
            return previous
        }
        if let wanted = preferredFileId {
            logger.warning("Requested fileId=\(wanted, privacy: .public) is unavailable; falling back to automatic selection")
        }
        return Self.selectVersion(from: versions, lastFileId: lastFileId, preferredQuality: preferredQuality)
    }

    /// Makes a prepared Jellyfin playback the current one and retires the
    /// one it replaces. PlaybackInfo doesn't open a stream
    /// (AutoOpenLiveStream is false), so a candidate that loses is simply
    /// dropped: a Jellyfin Stopped report would end this client's current
    /// playback, not just the candidate.
    ///
    /// `retiringAt` stops the outgoing playback at that position rather than
    /// its last report, for an AirPlay hand-off that moves on from where
    /// Lucid is right now. A playback that never reported still stops
    /// without a position, so it saves no resume point.
    func adoptJellyfinPlayback(
        _ playback: JellyfinPlayback,
        prepared: PreparedPlayback,
        metadata: JellyfinPlayback.Metadata,
        attempt: UUID,
        retiringAt position: Double? = nil
    ) async throws {
        try validateJellyfinStart(attempt)
        await waitForJellyfinTransition()
        try validateJellyfinStart(attempt)

        jellyfinTransitionInProgress = true
        jellyfinTransitionPlayback = jellyfinPlayback
        defer { finishJellyfinTransition() }

        /// Re-checks the sign-in, then that this start is still wanted.
        func confirmSignIn() async throws {
            try await metadata.connection.validate()
            try validateJellyfinStart(attempt)
        }

        // New progress waits for the transition, so this lets the last write
        // land before the old playback stops.
        _ = await progressWriteTail?.value
        try validateJellyfinStart(attempt)
        try await confirmSignIn()

        // Let go of the old playback before retiring it, so a cancelled
        // replacement can never leave the bridge holding one that's stopped.
        let outgoing = jellyfinPlayback
        jellyfinPlayback = nil
        sessionId = nil
        currentSession = nil
        if let outgoing {
            // A separate task, so cancelling this start can't cut the stop
            // short.
            let stopsAtPosition = position != nil && outgoing === reportedJellyfinPlayback
            let stop = Task {
                if stopsAtPosition, let position {
                    try await outgoing.report(position: position, isPaused: true, stopping: true)
                } else {
                    try await outgoing.retireForReplacement()
                }
            }
            if case .failure(let error) = await stop.result {
                logger.warning("Jellyfin replacement stop failed: \(MediaLogRedactor.sanitize(error), privacy: .public)")
            }
            try validateJellyfinStart(attempt)
        }
        try await confirmSignIn()
        jellyfinPlayback = playback
        adoptSession(prepared.session)
    }

    func adoptSession(_ session: PlaybackSessionResponse) {
        sessionId = session.sessionId
        currentSession = session
        consecutiveProgressFailures = 0
        #if os(iOS) || os(tvOS)
        AppHealthMonitor.playMethodChanged(session.playMethod)
        DiagTrace.breadcrumb(
            .essential,
            category: .playback,
            tag: "PlaybackSession",
            message: "playback session adopted",
            attrs: ["session_id": .string(session.sessionId), "play_method": .string(session.playMethod)]
        )
        #endif
    }

    /// Ordinary playback starts at 0 when starting over, otherwise at the explicit or
    /// stored resume point. Measured against the shorter of the two duration
    /// hints, a resume point in the last five seconds starts again from 0,
    /// unless `allowNearEndResume` is set, in which case a point at or past
    /// the end is moved just inside it.
    ///
    /// A Home card's position counts only when the item came without
    /// progress. Home can be older than the server, whose answer also covers
    /// a finished title or one put back to the start.
    func resolvedStartPosition(
        _ request: StartRequest, storedPosition: Double?, storedDuration: Double?, selectedDuration: Double?,
        carriesProgress: Bool = true
    ) -> Double? {
        // resolveStart already validated the exact edition and its duration.
        // The stored duration may describe a different, shorter cut.
        if let transfer = request.handoff { return transfer.position }
        if request.startFromBeginning { return 0 }
        guard let wanted = Self.usableResumePosition(request.resumePosition)
            ?? (carriesProgress ? nil : Self.usableResumePosition(request.cardPosition))
            ?? Self.usableResumePosition(storedPosition) else { return nil }
        let hints = [storedDuration, selectedDuration]
        guard let length = hints.compactMap({ $0 }).filter({ $0.isFinite && $0 > 0 }).min() else {
            return wanted
        }

        if request.allowNearEndResume {
            if wanted < length { return wanted }
            let inside = max(0, length - Self.pastEndBackoff)
            logger.warning(
                "Resume position \(wanted, privacy: .public) reached/passed duration hint \(length, privacy: .public); clamping transient resume to \(inside, privacy: .public)"
            )
            return inside
        }

        if wanted < max(0, length - Self.nearEndRestartWindow) { return wanted }
        logger.info(
            "Suppressing resume position \(wanted, privacy: .public) near duration hint \(length, privacy: .public); restarting from beginning"
        )
        return 0
    }
}
