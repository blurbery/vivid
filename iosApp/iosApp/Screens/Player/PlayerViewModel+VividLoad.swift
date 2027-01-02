import Foundation
import OSLog

/// Opening a prepared session in Lucid Engine and publishing what it reports
/// back: its audio, subtitle and chapter inventory, and the track picks held
/// until the load is established.
extension PlayerViewModel {
    // MARK: Opening a source

    /// Opens `prepared` in the engine and waits for its startup to finish.
    ///
    /// Every load goes through here: fresh loads, replans and same-route
    /// reloads. `startOrigin` is the viewer's own start or, by default,
    /// anything else, which opens paused while playback is held. It throws
    /// `CancellationError` when a newer load replaced this one, and the
    /// engine's failure otherwise. Once the load is established
    /// it mounts the session's subtitle files, publishes the inventory,
    /// restores subtitle picks, and re-applies volume, rate, gravity and
    /// subtitle style to the new engine.
    func loadVivid(
        prepared: PreparedPlayback,
        streamRequest: StreamRequest,
        expectedStreamLoadGeneration: UInt64,
        resumeSourcePosition: Double? = nil,
        shouldPlayWhenReady: Bool,
        startOrigin: PlaybackStartOrigin = .automatic,
        resetSource: OpenedSource? = nil
    ) async throws {
        try requireCurrentStreamLoad(expectedStreamLoadGeneration)
        let restoringSameFile = resetSource?.prepared.watchDetail.contentId == prepared.watchDetail.contentId
            && resetSource?.prepared.selectedVersion.fileId == prepared.selectedVersion.fileId
        let addedSubtitles = restoringSameFile ? resetSource?.addedSubtitles ?? [] : []
        if restoringSameFile {
            // A fetch on the old engine cannot finish on the new one.
            // Restoration starts it again if the job has completed.
            siloTranslationHandoffTask?.cancel()
            siloTranslationHandoffTask = nil
        }
        lazySubtitleSidecars = [:]
        siloEmbeddedSubtitleRows = [:]
        siloEmbeddedSubtitleStreams = [:]
        // A live Silo translation can finish while the replacement opens.
        // Let its event use this load's credentials from the start.
        lazySubtitleSidecarRequest = restoringSameFile && prepared.protocolV3 != nil && lazySubtitleSidecarRequest != nil
            ? streamRequest : nil
        #if os(iOS) || os(tvOS)
        PlaybackSessionRecorder.shared.setPlayMethod(prepared.session.playMethod)
        // A repeated queue selection is a new viewing, even on the same file.
        if isStartingQueuedSelection {
            removeOpenSubtitleFiles(openSubtitleFiles.clear())
            localExternalSubtitlePick = nil
        }
        removeOpenSubtitleFiles(openSubtitleFiles.prepare(contentID: prepared.watchDetail.contentId))
        // Files kept for the same item take the offset saved for this version.
        if !restoringSameFile {
            refreshOpenSubtitleOffsets(contentID: prepared.watchDetail.contentId, fileID: prepared.selectedVersion.fileId)
        }
        #endif
        loadAudioOrdinal = prepared.session.audioTrackIndex
        if let seed = viewingAudioSeedOrdinal {
            viewingAudioSeedOrdinal = nil
            viewingAudioLanguage = Self.viewingAudioLanguage(
                stream: nil,
                catalog: prepared.selectedVersion.audioTracks ?? [],
                ordinal: seed
            )
        }
        let spec = try makeVividLoadSpec(
            prepared: prepared,
            streamRequest: streamRequest,
            resumeSourcePosition: resumeSourcePosition
        )

        try requireCurrentStreamLoad(expectedStreamLoadGeneration)
        isLoading = true
        isBuffering = false
        isLoadingSubtitles = false
        bufferingProgress = nil
        scrubPreviewProvider.endSession(keepingSheets: true)
        #if os(tvOS)
        vividPlaybackController.engine.preferLosslessAudio = settings.preferLosslessAudio
        #endif
        vividPlaybackController.engine.transientRecoveryBudget = transientRecoveryBudget
        let groupPlayHeld = startOrigin.isAutomatic
            && PrismCenter.shared.holdsAutoplay(for: self, contentId: prepared.watchDetail.contentId)
        let loadEpoch = vividPlaybackController.beginLoad(
            spec, shouldPlayWhenReady: shouldPlayWhenReady && !groupPlayHeld, origin: startOrigin)
        vividPlaybackController.engine.refreshSourceHeaders = { @MainActor [weak self] in
            await self?.refreshDirectSourceHeaders(epoch: loadEpoch, generation: expectedStreamLoadGeneration)
        }
        activeVividLoadEpoch = loadEpoch
        // Kept for every source, so a new engine can open the same one after
        // a media services reset.
        openedSource = OpenedSource(epoch: loadEpoch, prepared: prepared, streamRequest: streamRequest,
                                    restoringSubtitles: restoringSameFile)
        establishedVividLoadEpoch = nil
        lastVividAudioTrackSwitchFailure = nil
        committedProtocolV3LoadEpoch = nil
        pendingProtocolV3FirstFrameEpoch = nil
        directStartWatchTask?.cancel()
        directStartWatchTask = nil
        if let gateway = prepared.protocolV3?.directGateway {
            watchDirectStart(gateway: gateway, loadEpoch: loadEpoch)
        }
        let resetsAtStartup = vividPlaybackController.mediaServicesResets
        do {
            try await vividPlaybackController.finishLoad(loadEpoch)
            // A rebuild's replacement that began a new latest-playback
            // record takes the reset's remaining outcomes with it.
            if resetSource != nil {
                PlaybackSessionRecorder.shared.continueMediaServicesRebuild(from: mediaServicesResetSessionID)
            }
        } catch {
            directStartWatchTask?.cancel()
            directStartWatchTask = nil
            // finishLoad drops a failed engine. If another reset killed it
            // during startup, this task still owns the source and the exact
            // start position. Only a newer reset permits another attempt.
            if mediaServicesRebuildPending,
               vividPlaybackController.mediaServicesResets != resetsAtStartup,
               activeVividLoadEpoch == loadEpoch, !isDisposed, !Task.isCancelled,
               expectedStreamLoadGeneration == streamLoadGeneration {
                mediaServicesRebuildPending = false
                resetRebuildInFlight = true
                if pendingUnexpectedEndEpoch == loadEpoch { pendingUnexpectedEndEpoch = nil }
                openedSource?.addedSubtitles.append(contentsOf: addedSubtitles)
                // A seek committed while this engine was starting reached no
                // engine, and its own answer is dropped with this epoch. The
                // retry opens at its target, or queues it as a reanchor when
                // the stream can't reach it.
                var retryPosition = resumeSourcePosition
                if let target = seekTargetTime ?? resetRebuildSeek?.target {
                    if let opensAt = positionForRebuild(
                        seekTarget: target, timeline: spec.timeline, isProtocolV3: prepared.protocolV3 != nil
                    ) {
                        retryPosition = opensAt
                    }
                } else {
                    currentTime = resumeSourcePosition ?? movieTime(for: prepared.session)
                }
                PlaybackSessionRecorder.shared.mediaServicesRebuild("started", sessionID: mediaServicesResetSessionID)
                return try await loadVivid(
                    prepared: prepared, streamRequest: streamRequest,
                    expectedStreamLoadGeneration: expectedStreamLoadGeneration,
                    resumeSourcePosition: retryPosition,
                    shouldPlayWhenReady: vividPlaybackController.shouldPlayWhenReady,
                    startOrigin: vividPlaybackController.playOrigin ?? .automatic, resetSource: openedSource
                )
            }
            let resolved = resolveAbandonedVividLoad(
                error,
                epoch: loadEpoch,
                expectedStreamLoadGeneration: expectedStreamLoadGeneration
            )
            if activeVividLoadEpoch == loadEpoch {
                // Keep a Play made while this intro was opening. The fallback
                // still checks its generation against any later interruption.
                if !(resolved is CancellationError), isPlayingCinemaIntro,
                   case .viewer(let stamp) = vividPlaybackController.playOrigin {
                    cinemaIntroQueue?.startGeneration = stamp.holdGeneration
                }
                activeVividLoadEpoch = nil
                establishedVividLoadEpoch = nil
                committedProtocolV3LoadEpoch = nil
                pendingProtocolV3FirstFrameEpoch = nil
            }
            if !(resolved is CancellationError), vividPlaybackController.activeLoadEpoch == loadEpoch {
                // The engine abandoned this load, not the app. Nothing else
                // tears the source down, and the caller is about to retire
                // its server session.
                disposeVividPlayback()
            }
            throw resolved
        }
        do {
            try requireCurrentStreamLoad(expectedStreamLoadGeneration)
            guard activeVividLoadEpoch == loadEpoch, vividPlaybackController.activeLoadEpoch == loadEpoch else {
                throw CancellationError()
            }
            if let embedded = prepared.protocolV3?.plan.subtitle.embedded {
                try vividPlaybackController.validateEmbeddedSubtitleSelection(embedded.streamIndex)
            }
        } catch {
            if vividPlaybackController.activeLoadEpoch == loadEpoch {
                disposeVividPlayback()
            }
            throw error
        }
        // Startup finished on this epoch, so the decode route is settled and
        // deferred track picks may drive the engine.
        establishedVividLoadEpoch = loadEpoch
        directStartWatchTask?.cancel()
        directStartWatchTask = nil
        scrubPreviewProvider.activate(
            spec,
            sheets: scrubPreviewSheetSource(prepared: prepared, streamRequest: streamRequest),
            startSourceTime: resumeSourcePosition ?? movieTime(for: prepared.session)
        )
        #if os(iOS) || os(tvOS)
        mountSessionSubtitleFiles(prepared: prepared, streamRequest: streamRequest)
        // A translation or subtitle_ready can add a stored file after
        // startup. Resolve it again with the current API origin and headers.
        // A replacement plan's own inventory takes precedence.
        if let plan = prepared.protocolV3?.plan {
            for item in addedSubtitles where offerSiloSidecar(
                item, request: streamRequest, nativeApiMajor: plan.nativeApiMajor
            ) {
                openedSource?.addedSubtitles.append(item)
            }
        }
        #endif
        openedSource?.restoringSubtitles = false
        adoptVividInventory()
        if incomingHandoff == nil {
            #if os(iOS) || os(tvOS)
            withoutNotingViewer { restoreSubtitleChoicesAfterLoad(prepared: prepared) }
            #endif
            restoreLocalExternalSubtitlePick(prepared: prepared)
            restoreSiloTranslationAfterLoad(prepared: prepared)
            if restoringSameFile, siloTranslationHandoffTask != nil {
                openedSource?.waitingForResetTranslation = true
            }
        } else {
            // Only the transferred track belongs to this start. Do not
            // consume staged choices or change the receiver’s saved picks.
            localExternalSubtitlePick = nil
            endSiloTranslation(updatingTracks: false)
            if prepared.protocolV3 != nil, lazySubtitleSidecarRequest != nil {
                refreshSiloTranslationAvailability()
            }
        }
        // The hold is asked again now the load has opened, as one can begin
        // meanwhile: a play intent kept from before it must not start the
        // engine, and a speed applied with that intent would on an AVPlayer
        // route. A Play the viewer pressed meanwhile ended the hold, so that
        // one plays.
        if let origin = vividPlaybackController.playOrigin,
           !VividPlaybackHold.shared.permitsPlay(origin)
            || (origin.isAutomatic && PrismCenter.shared.holdsAutoplay(for: self, contentId: prepared.watchDetail.contentId)) {
            vividPlaybackController.pause()
        }
        reapplyVividGain()
        // A new engine starts with Settings' style and the plain subtitle
        // delay. Re-apply the current ones, including an OpenSubtitles file's
        // own offset, which no view change would otherwise send after a reload.
        applySubtitleAppearanceToPlayer()

        vividPlaybackController.applyPlayIntentAfterLoad()
        // The first frame can land while the load is still finishing, before
        // previews were readied, and that milestone only fires once.
        if startedVividLoadEpoch == loadEpoch {
            if prepared.protocolV3 == nil { finishQueuedStart(started: true) }
            if programme?.isPreview != true { scrubPreviewProvider.playbackStarted() }
        }
    }

    /// Where this playback's seek-bar preview sheets come from, if its server
    /// can have any. Jellyfin's arrive with the item; Silo's are one optional
    /// request, skipped when the server already said the file has none;
    /// Emby's are a container file whose index is read on demand.
    /// Downloads have none.
    func scrubPreviewSheetSource(
        prepared: PreparedPlayback,
        streamRequest: StreamRequest
    ) -> VividScrubPreviewProvider.SheetSource? {
        guard !streamRequest.url.isFileURL else { return nil }
        if let sheets = prepared.scrubPreviewSheets {
            return .init(key: sheets.key) { sheets }
        }
        if let container = prepared.scrubPreviewContainer {
            let loader = EmbyScrubPreviews.Loader(container)
            return .init(key: container.key) { await loader.load() }
        }
        guard prepared.protocolV3 != nil, prepared.selectedVersion.codecVideo != nil,
              prepared.selectedVersion.trickplayAvailable != false else { return nil }
        let contentID = prepared.watchDetail.contentId
        let fileID = prepared.selectedVersion.fileId
        return .init(key: SiloScrubPreviews.key(contentID: contentID, fileID: fileID)) {
            await SiloScrubPreviews.load(contentID: contentID, fileID: fileID)
        }
    }

    /// The engine spec for a prepared session: a Silo plan, a download's
    /// local file, or an Emby or Jellyfin URL played directly.
    ///
    /// Vivid only offers videos from downloads, Emby and Jellyfin, so those
    /// never load audio-only. A server can leave the video codec out of an
    /// item's details, and treating that as sound only would turn the picture
    /// and Picture in Picture off. Only a Silo plan can ask for audio-only.
    func makeVividLoadSpec(
        prepared: PreparedPlayback,
        streamRequest: StreamRequest,
        resumeSourcePosition: Double?
    ) throws -> VividLoadSpec {
        let preferredSubtitles = subtitleOrderingLanguage.map { [$0] } ?? []
        let catalogAudio = prepared.selectedVersion.audioTracks ?? []
        let preferredAudio = VividInitialAudioPreference.languages(
            selectedOrdinal: prepared.protocolV3?.plan.selectedTracks.audio?.index,
            tracks: catalogAudio,
            fallbackLanguage: VividInitialAudioPreference.preferredLanguage(
                viewing: viewingAudioLanguage ?? savedTracks(for: prepared.watchDetail)?.audio,
                settings: settings.audioLanguage,
                tracks: catalogAudio
            )
        )
        let forwardBufferSegments = settings.bufferAhead.forwardBufferSegments
        if let v3 = prepared.protocolV3 {
            var spec = try VividLoadSpec(
                validating: v3.plan,
                sessionID: prepared.session.sessionId,
                matchContentEnabled: VividDisplayContext.matchContentEnabled,
                sourceURLOverride: streamRequest.url,
                requestHeaders: streamRequest.headers,
                // Subtitle artefacts, inventory sidecars and font bundles stay
                // relative API-origin routes even when the media moved to a
                // proxy, so this resolver never accepts absolute URLs.
                resolveURL: { raw in
                    StreamRequest.resolve(
                        rawURL: raw,
                        serverURL: streamRequest.serverUrl,
                        additionalHeaders: [:],
                        accessToken: nil,
                        requiresHeaderAuthenticatedMedia: true,
                        nativeApiMajor: v3.plan.nativeApiMajor
                    )?.url
                },
                apiOriginURL: URL(string: streamRequest.serverUrl),
                preferredAudioLanguages: preferredAudio,
                forwardBufferSegments: forwardBufferSegments,
                resumeSourcePosition: resumeSourcePosition
            )
            spec.usesDirectTransport = v3.directGateway != nil
            return spec
        }
        if streamRequest.url.isFileURL {
            return try VividLoadSpec(
                offlineURL: streamRequest.url,
                // A rebuild after a media services reset starts where
                // playback was.
                startPosition: resumeSourcePosition ?? prepared.session.position,
                audioOnly: false,
                audioTrackOrdinal: prepared.session.audioTrackIndex,
                preferredAudioLanguages: preferredAudio,
                preferredSubtitleLanguages: preferredSubtitles,
                forwardBufferSegments: forwardBufferSegments
            )
        }
        return try VividLoadSpec(
            directURL: streamRequest.url,
            headers: streamRequest.headers,
            // A reopen after a dropped connection starts where playback was.
            startPosition: resumeSourcePosition ?? prepared.session.position,
            audioOnly: false,
            nativeAudioStreamIndex: prepared.nativeAudioStreamIndex,
            nativeHLS: prepared.nativeHLS,
            isGrowingStream: prepared.isGrowingStream,
            // A provider with its own quality menu follows Match Content;
            // anything else always matches.
            matchContentEnabled: prepared.nativeQualityOptions == nil ? true : VividDisplayContext.matchContentEnabled,
            preferredAudioLanguages: preferredAudio,
            preferredSubtitleLanguages: preferredSubtitles,
            forwardBufferSegments: forwardBufferSegments,
            followsRedirects: !streamRequest.staysOnServer
        )
    }

    #if os(iOS) || os(tvOS)
    /// Adds the session's subtitle files to the engine, or offers them as
    /// rows: Emby and Jellyfin files beside the media (and text streams while
    /// transcoding), a download's files, Silo's files and stored subtitles,
    /// and this item's OpenSubtitles files.
    func mountSessionSubtitleFiles(prepared: PreparedPlayback, streamRequest: StreamRequest) {
        if MediaServerProvider.active.usesNativeUser, prepared.protocolV3 == nil, !streamRequest.url.isFileURL {
            for sidecar in prepared.session.subtitleUrls ?? [] {
                guard let url = URL(string: sidecar.url) else { continue }
                vividPlaybackController.addExternalSubtitleTrack(
                    Self.externalSubtitleTrack(sidecar, url: url, headers: streamRequest.headers),
                    appTrackID: SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: sidecar.index)
                )
            }
        }
        // A download keeps its subtitle files beside the media. Only local
        // files inside the downloads folder are added, with no headers.
        if streamRequest.url.isFileURL {
            let downloads = DownloadFilePaths.rootDirectory().standardizedFileURL.path + "/"
            for sidecar in prepared.session.subtitleUrls ?? [] {
                guard let url = URL(string: sidecar.url), url.isFileURL,
                      url.standardizedFileURL.path.hasPrefix(downloads) else { continue }
                vividPlaybackController.addExternalSubtitleTrack(
                    Self.externalSubtitleTrack(sidecar, url: url, headers: nil),
                    appTrackID: SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: sidecar.index)
                )
            }
        }
        // Silo's files are offered as rows and fetched only when chosen;
        // Silo is never told. Its HLS streams and remuxes carry no subtitle
        // streams, so there the file's own text subtitles are offered the
        // same way, from the files Silo serves for them. The stored file
        // carries them itself and the engine lists them.
        if let v3 = prepared.protocolV3, !streamRequest.url.isFileURL {
            lazySubtitleSidecarRequest = streamRequest
            let offersEmbedded = Self.siloStreamOmitsEmbeddedSubtitles(v3.plan)
            for item in v3.plan.subtitle.inventory {
                offerSiloSidecar(
                    item, request: streamRequest, nativeApiMajor: v3.plan.nativeApiMajor,
                    embeddedIn: offersEmbedded ? (v3.plan.subtitle.inventory, prepared.selectedVersion) : nil
                )
            }
        }
        for entry in openSubtitleFiles.entries.values {
            vividPlaybackController.addExternalSubtitleTrack(
                ExternalSubtitleTrack(
                    url: entry.url, name: "OpenSubtitles · " + entry.name, language: entry.language,
                    isHearingImpaired: entry.hearingImpaired, formatHint: "srt"
                ),
                appTrackID: entry.id
            )
        }
    }

    static func externalSubtitleTrack(
        _ sidecar: SubtitleUrl,
        url: URL,
        headers: [String: String]?
    ) -> ExternalSubtitleTrack {
        ExternalSubtitleTrack(
            url: url,
            name: sidecar.label ?? String(localized: "External"),
            language: sidecar.language,
            isForced: sidecar.forced ?? false,
            isHearingImpaired: sidecar.hearingImpaired ?? false,
            isDefault: sidecar.default ?? false,
            httpHeaders: headers,
            formatHint: sidecar.codec,
            embeddedTitle: sidecar.embeddedTitle
        )
    }

    var isStartingQueuedSelection: Bool {
        startedFromQueue && !isPlayingCinemaIntro && (pendingQueueEntry != nil || failedQueueEntry != nil)
    }

    func queuedDownload(contentID: String, fileID: Int, revision: UUID) -> QueuedOpenSubtitle? {
        guard isStartingQueuedSelection, playbackQueueScope == playbackQueue.scopeID,
              let entry = pendingQueueEntry ?? failedQueueEntry,
              entry.contentId == contentID, entry.preferredFileId == fileID,
              let download = entry.downloadedSubtitle, download.revision == revision else { return nil }
        return download
    }

    /// A detail pick belongs to one file. A fallback edition can have
    /// entirely different streams at the same indexes.
    func queuedSubtitleChoice(contentID: String, fileID: Int) -> LucidSubtitleInventory.Choice? {
        guard startedFromQueue, !isPlayingCinemaIntro, playbackQueueScope == playbackQueue.scopeID,
              let entry = pendingQueueEntry ?? failedQueueEntry,
              entry.contentId == contentID, entry.preferredFileId == fileID else { return nil }
        return entry.subtitleChoice
    }

    private func mountDownloadedSubtitle(_ result: OpenSubtitleResult, data: Data, context: OpenSubtitlePlaybackContext) {
        do {
            try useSavedOpenSubtitle(result, data: data, expected: context)
        } catch {
            showNotice(title: String(localized: "Subtitles"),
                       message: String(localized: "Unable to load the downloaded subtitle"),
                       tone: .warning, duration: 5)
        }
    }

    private func restoreSubtitleChoicesAfterLoad(prepared: PreparedPlayback) {
        // Putting a choice back isn't the viewer making a new one.
        let picks = subtitlePickCount
        defer { subtitlePickCount = picks }
        if let choice = queuedSubtitleChoice(contentID: prepared.watchDetail.contentId,
                                             fileID: prepared.selectedVersion.fileId) {
            // A repeated edition may still have a sidecar from its last
            // viewing. The queued selection, including Off, owns this start.
            localExternalSubtitlePick = nil
            applyDetailSubtitleChoice(choice, prepared: prepared)
            return
        }
        if isStartingQueuedSelection {
            // Auto must not adopt a later staged or remembered choice.
            guard let context = openSubtitleContext,
                  (pendingQueueEntry ?? failedQueueEntry)?.downloadedSubtitle != nil else { return }
            let store = OpenSubtitlesStore.shared
            store.reload()
            guard let download = queuedDownload(contentID: context.contentID,
                                                 fileID: prepared.selectedVersion.fileId,
                                                 revision: store.revision) else { return }
            mountDownloadedSubtitle(download.result, data: download.data, context: context)
            return
        }
        if !startedFromQueue, let context = openSubtitleContext,
           let pending = OpenSubtitlesStore.shared.takeStaged(contentID: context.contentID, fileID: currentSelectedVersion?.fileId) {
            mountDownloadedSubtitle(pending.result, data: pending.data, context: context)
        }
        if !startedFromQueue { restoreRememberedOpenSubtitle() }
        if let id = openSubtitleFiles.selectedID, let track = subtitleTracks.first(where: { $0.trackId == id }) {
            selectSubtitle(track)
        }
        // A later menu pick is for ordinary Play. A queued Auto start or
        // subsequent quality reload must not steal it.
        guard !startedFromQueue, let context = openSubtitleContext,
              let choice = LucidSubtitleInventory.shared.takeChoice(
                  contentID: context.contentID, fileID: currentSelectedVersion?.fileId
              ) else { return }
        applyDetailSubtitleChoice(choice, prepared: prepared)
    }

    private func applyDetailSubtitleChoice(_ choice: LucidSubtitleInventory.Choice, prepared: PreparedPlayback) {
        if let storedID = choice.storedSubtitleID {
            // A subtitle Silo stores is found by its row, not its position.
            if let id = ServerSubtitleSidecars.sidecarTrackID(storedSubtitleID: storedID, in: lazySubtitleSidecars),
               let track = subtitleTracks.first(where: { $0.trackId == id }) {
                selectSubtitle(track)
            }
        } else if let id = choice.trackID, let track = subtitleRow(forDetailChoice: id, plan: prepared.protocolV3?.plan) {
            selectSubtitle(track)
        } else if choice.trackID == nil {
            disableSubtitles()
        }
    }
    #endif

    /// The row a detail-page choice names, if this load lists it: one of the
    /// engine's embedded tracks, or a server subtitle file by its ID.
    func subtitleRow(forDetailChoice id: Int64, plan: PlaybackV3Plan?) -> PlayerTrack? {
        // An Emby or Jellyfin transcode carries none of the file's subtitle
        // streams. The server's file or burn-in row for the same stream
        // stands in, keyed by its stream index in the sidecar ID space. A
        // burn-in this load already asked for and didn't get isn't picked
        // again: a queued title keeps its choice until its first frame and
        // would reload for it over and over.
        if plan == nil, let transcode = serverTranscodeSubtitles, !SubtitleTrackIdSpace.isSidecar(id) {
            guard let index = Int(exactly: id), index >= 0, index != transcode.failedIndex else { return nil }
            let rowID = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: index)
            return subtitleTracks.first { $0.trackId == rowID }
        }
        if let track = subtitleTracks.first(where: {
            // A row in the sidecar ID space is a server file whatever it
            // reads as: the choice names a file beside the media by its
            // position, which must not land on one of the file's own streams
            // that the plan lists at that index.
            $0.trackId == id && ((!$0.isExternal && !SubtitleTrackIdSpace.isSidecar($0.trackId))
                || (isServerSidecarSubtitle($0.trackId)
                    && ServerSubtitleSidecars.siloOrdinalAgrees(
                        id, plan: plan, catalog: currentSelectedVersion?.subtitleTracks
                    )))
        }) {
            return track
        }
        // The detail page names an embedded track by its stream index. On a
        // Silo stream without subtitle streams that's the file Silo serves
        // for the same stream.
        return siloEmbeddedSubtitleRow(streamIndex: Int(exactly: id))
    }

    /// Re-applies a Silo subtitle file picked on this device when the reload
    /// is of the same file, or forgets it otherwise. A stored subtitle can sit
    /// at another index in the new plan, so it's found by its stored ID.
    private func restoreLocalExternalSubtitlePick(prepared: PreparedPlayback) {
        guard let pick = localExternalSubtitlePick else { return }
        var trackID: Int64? = pick.trackID
        if let storedID = pick.storedID {
            trackID = ServerSubtitleSidecars.sidecarTrackID(storedSubtitleID: storedID, in: lazySubtitleSidecars)
        }
        if pick.contentID == prepared.watchDetail.contentId, pick.fileID == currentSelectedVersion?.fileId,
           let trackID, lazySubtitleSidecars[trackID] != nil {
            selectedSubtitleId = trackID
            applySubtitleTrackSelection(trackID, reason: "restored_local_external")
        } else {
            localExternalSubtitlePick = nil
        }
    }

    private func reapplyVividGain() {
        vividPlaybackController.setVolume(userVolume)
        vividPlaybackController.setMuted(userMuted)
        vividPlaybackController.setRate(Float(prismEffectivePlaybackSpeed))
        vividPlaybackController.engine.videoGravity = settings.videoGravity.avGravity
    }

    // MARK: Silo subtitle files

    /// Offers a Silo inventory item the player fetches itself (a text file
    /// beside the media, or a text subtitle Silo stores) as a subtitle row.
    /// Any other item, or one at an index already offered, is left alone.
    ///
    /// With `embeddedIn` (the plan's inventory and the file, given only when
    /// the stream being opened carries no subtitle streams) the file's own
    /// text subtitle streams are offered too, from the files Silo serves for
    /// them.
    @discardableResult
    func offerSiloSidecar(
        _ item: PlaybackV3SubtitleInventoryItem,
        request: StreamRequest,
        nativeApiMajor: Int?,
        embeddedIn embeddedContext: (inventory: [PlaybackV3SubtitleInventoryItem], version: FileVersion)? = nil
    ) -> Bool {
        let trackID = SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: item.combinedIndex)
        let isEmbedded = embeddedContext != nil && ServerSubtitleSidecars.isSiloEmbeddedSidecar(item)
        guard isEmbedded || ServerSubtitleSidecars.isSiloLocalSidecar(item), item.combinedIndex >= 0,
              lazySubtitleSidecars[trackID] == nil,
              let raw = item.url?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = StreamRequest.resolve(
                  rawURL: raw, serverURL: request.serverUrl,
                  additionalHeaders: [:], accessToken: nil, requiresHeaderAuthenticatedMedia: true,
                  nativeApiMajor: nativeApiMajor
              )?.url else { return false }
        let apiOrigin = URL(string: request.serverUrl)
        lazySubtitleSidecars[trackID] = ExternalSubtitleTrack(
            url: url,
            name: item.label ?? String(localized: "External"),
            language: item.language,
            isForced: item.forced,
            isHearingImpaired: item.hearingImpaired,
            isDefault: item.default,
            // A proxied stream's own headers leave out the profile; the file
            // is on the API origin, so it gets the API origin's headers.
            httpHeaders: VividLoadSpec.subtitleRequestHeaders(
                request.apiOriginHeaders ?? request.headers, resourceURL: url, trustedOriginURLs: [apiOrigin].compactMap { $0 }
            ),
            formatHint: url.pathExtension.lowercased()
        )
        if isEmbedded, let embeddedContext {
            let streamIndex = ServerSubtitleSidecars.siloEmbeddedStreamIndex(
                item, inventory: embeddedContext.inventory, version: embeddedContext.version)
            let catalogued = streamIndex.flatMap { index in
                embeddedContext.version.subtitleTracks?.first { $0.external != true && $0.selectionIndex == index }
            }
            siloEmbeddedSubtitleRows[trackID] = ServerSubtitleSidecars.siloEmbeddedSidecarRow(
                item, streamIndex: streamIndex, embeddedTitle: catalogued?.embeddedTitle)
            siloEmbeddedSubtitleStreams[trackID] = streamIndex
        }
        return true
    }

    /// Whether a Silo plan's stream leaves out the file's subtitle streams.
    /// Only `original_http` plays the stored file; Silo's HLS streams and
    /// progressive remuxes are made without subtitle streams.
    static func siloStreamOmitsEmbeddedSubtitles(_ plan: PlaybackV3Plan) -> Bool {
        plan.delivery != PlaybackProtocolV3.PlanDelivery.originalHTTP
    }

    /// The row for the file's subtitle stream at `streamIndex`, when Silo
    /// serves it as a file for this load.
    func siloEmbeddedSubtitleRow(streamIndex: Int?) -> PlayerTrack? {
        guard let streamIndex,
              let trackID = Self.siloEmbeddedSubtitleTrackID(streamIndex: streamIndex, in: siloEmbeddedSubtitleStreams)
        else { return nil }
        return subtitleTracks.first { $0.trackId == trackID }
    }

    /// The sidecar track ID of the embedded stream at `streamIndex` (the
    /// lowest when a file's metadata names the stream twice).
    static func siloEmbeddedSubtitleTrackID(streamIndex: Int, in streams: [Int64: Int]) -> Int64? {
        streams.filter { $0.value == streamIndex }.keys.min()
    }

    /// Picker rows for Silo subtitle files not fetched yet, in combined index
    /// order: files beside the media, then stored subtitles. They follow the
    /// engine's own tracks in the list Auto reads. The file's own streams
    /// that Silo serves as files (`embedded`) take their own rows and come
    /// first, where the engine's embedded tracks would be.
    static func siloSidecarRows(
        _ sidecars: [Int64: ExternalSubtitleTrack],
        embedded: [Int64: PlayerTrack] = [:]
    ) -> [PlayerTrack] {
        let ordered = sidecars.sorted { $0.key < $1.key }
        let embeddedRows = ordered.compactMap { embedded[$0.key] }
        return embeddedRows + ordered.filter { embedded[$0.key] == nil }.map { id, sidecar in
            PlayerTrack(
                trackId: id, kind: .sub, title: sidecar.name, lang: sidecar.language, codec: nil,
                audioChannelCount: nil, bitrate: nil, isDefault: sidecar.isDefault, isForced: sidecar.isForced,
                isHearingImpaired: sidecar.isHearingImpaired, isExternal: true, isSelected: false,
                ffIndex: nil, srcId: SubtitleTrackIdSpace.sidecarIndex(from: id)
            )
        }
    }

    /// Whether the engine's subtitle list may be kept as the file's own, for
    /// the detail page's subtitle menu. Only a load of the stored file lists
    /// what the file has. A server stream (a Silo HLS stream or remux, an
    /// Emby or Jellyfin transcode) carries none of the file's subtitle
    /// streams, and keeping its empty list would hide the file's subtitles
    /// from the detail page until the entry expired.
    static func recordsFileSubtitleInventory(sessionReady: Bool, playsStoredFile: Bool?) -> Bool {
        sessionReady && playsStoredFile == true
    }

    /// `row` with its selection set.
    static func subtitleRow(_ row: PlayerTrack, isSelected: Bool) -> PlayerTrack {
        PlayerTrack(
            trackId: row.trackId, kind: row.kind, title: row.title, lang: row.lang, codec: row.codec,
            audioChannelCount: row.audioChannelCount, bitrate: row.bitrate, isDefault: row.isDefault,
            isForced: row.isForced, isHearingImpaired: row.isHearingImpaired, isExternal: row.isExternal,
            isSelected: isSelected, ffIndex: row.ffIndex, srcId: row.srcId, embeddedTitle: row.embeddedTitle
        )
    }

    /// Puts the rows for the file's own streams that Silo serves as files
    /// together, in combined index order, where the engine's embedded tracks
    /// would be: ahead of every subtitle file. A fetched one would otherwise
    /// move among the files, and Auto's tie-break follows this order.
    static func orderedSiloEmbeddedRows(_ rows: [PlayerTrack], embedded: [Int64: PlayerTrack]) -> [PlayerTrack] {
        guard !embedded.isEmpty else { return rows }
        let embeddedRows = rows.filter { embedded[$0.trackId] != nil }.sorted { $0.trackId < $1.trackId }
        let others = rows.filter { embedded[$0.trackId] == nil }
        let firstFile = others.firstIndex { $0.isExternal } ?? others.count
        return Array(others[..<firstFile]) + embeddedRows + Array(others[firstFile...])
    }

    // MARK: Load state

    /// Whether the engine may be driven off a deferred (not user-initiated)
    /// track pick for the active load.
    var isVividLoadEstablished: Bool {
        activeVividLoadEpoch != nil && establishedVividLoadEpoch == activeVividLoadEpoch
    }

    /// Tells "the app abandoned this load" from "the engine abandoned it".
    ///
    /// The engine's load unwinds as a cancellation whenever a newer engine
    /// generation replaces it, including one the engine started itself, as an
    /// audio track switch's pipeline rebuild does. Treating that as the app's
    /// own abort left the player on an endless spinner: no plan failure was
    /// reported and no replan ran. When nothing on the app side asked the
    /// load to stop, the cancellation is a failure, so the Silo route ladder
    /// (and its server transcode) gets to run.
    func resolveAbandonedVividLoad(
        _ error: Error,
        epoch: VividPlaybackController.LoadEpoch,
        expectedStreamLoadGeneration: UInt64
    ) -> Error {
        guard error is CancellationError,
              !Task.isCancelled,
              !isDisposed,
              expectedStreamLoadGeneration == streamLoadGeneration,
              activeVividLoadEpoch == epoch else {
            return error
        }
        let failure = lastVividAudioTrackSwitchFailure
            ?? vividPlaybackController.engine.errorInfo
            ?? PlaybackErrorInfo(
                kind: .audioTrackSwitchFailed,
                message: "Playback could not be set up with the selected audio track."
            )
        Self.logger.error(
            "Vivid abandoned an in-flight load (kind=\(failure.kind.rawValue, privacy: .public)); treating as a load failure"
        )
        return VividPlaybackController.LoadFailure(failure: failure, underlying: error)
    }

    /// Throws `CancellationError` once the task is cancelled, the player is
    /// gone or a newer load or replan moved the stream generation on.
    func requireCurrentStreamLoad(_ expectedGeneration: UInt64) throws {
        guard !Task.isCancelled, !isDisposed, expectedGeneration == streamLoadGeneration else {
            throw CancellationError()
        }
    }

    /// The source position a session starts at, on the movie timeline.
    func movieTime(for session: PlaybackSessionResponse) -> Double {
        let playerTime = session.position.isFinite ? session.position : 0
        let offset = session.timelineOffsetSeconds.isFinite ? session.timelineOffsetSeconds : 0
        return max(0, playerTime + offset)
    }

    // MARK: Inventory

    /// Publishes the engine's audio, subtitle and chapter lists and its
    /// selection, then applies the picks held for this load. Runs on every
    /// inventory change and once more when the load is established.
    func adoptVividInventory() {
        let engine = vividPlaybackController.engine
        let vividAudioTracks = engine.audioTracks.enumerated().map { ordinal, track in
            PlayerTrack(
                trackId: Int64(track.id),
                kind: .audio,
                title: track.name,
                lang: track.language,
                codec: track.codec,
                audioChannelCount: track.channels > 0 ? track.channels : nil,
                bitrate: track.bitrate > 0 ? track.bitrate : nil,
                isDefault: track.isDefault,
                isForced: track.isForced,
                isHearingImpaired: track.isHearingImpaired,
                isExternal: track.isExternal,
                isSelected: engine.activeAudioTrackIndex == track.id,
                ffIndex: track.sourceStreamIndex ?? track.id,
                srcId: ordinal
            )
        }
        // A Silo plan that isn't the original file carries one unnamed audio
        // stream, as an Emby or Jellyfin transcode does, so the picker lists
        // the file's tracks from the catalogue.
        let transcodeAudioOrdinal = serverTranscodeSubtitles == nil ? nil : loadAudioOrdinal
        audioTracksAreCatalogueRows = ApplePlaybackV3PlanAdapter.audioPickerListsCatalogue(
            vividTracks: vividAudioTracks,
            plan: activePreparedProtocolV3?.plan,
            version: currentSelectedVersion,
            transcodeAudioOrdinal: transcodeAudioOrdinal
        )
        audioTracks = ApplePlaybackV3PlanAdapter.audioPickerTracks(
            vividTracks: vividAudioTracks,
            plan: activePreparedProtocolV3?.plan,
            version: currentSelectedVersion,
            transcodeAudioOrdinal: transcodeAudioOrdinal
        )
        // External tracks the engine holds are listed only when they're ours:
        // an OpenSubtitles file, a server file in the sidecar ID space or a
        // Silo translation's live track.
        let vividSubtitleTracks = engine.subtitleTracks.filter { track in
            #if os(iOS) || os(tvOS)
            let appTrackID = vividPlaybackController.appSubtitleID(forVividID: track.id)
            return !track.isExternal || openSubtitleIDs.contains(appTrackID) || SubtitleTrackIdSpace.isSidecar(appTrackID)
                || appTrackID == SiloSubtitleTranslation.liveTrackID
            #endif
        }.map { track in
            if !track.isExternal {
                return LucidSubtitleInventory.playerTrack(track, selectedID: engine.activeSubtitleTrackIndex)
            }
            let appTrackID = vividPlaybackController.appSubtitleID(forVividID: track.id)
            // A live translation is named by its language alone; its row
            // shows the progress under it.
            if appTrackID == SiloSubtitleTranslation.liveTrackID {
                return PlayerTrack(
                    trackId: appTrackID, kind: .sub, title: nil, lang: track.language, codec: nil,
                    audioChannelCount: nil, bitrate: nil, isDefault: false, isForced: false,
                    isHearingImpaired: false, isExternal: true,
                    isSelected: engine.activeSubtitleTrackIndex == track.id, ffIndex: nil, srcId: nil
                )
            }
            // One of the file's own streams, fetched from Silo: it keeps the
            // row it had before it was chosen.
            if let row = siloEmbeddedSubtitleRows[appTrackID] {
                return Self.subtitleRow(row, isSelected: engine.activeSubtitleTrackIndex == track.id)
            }
            return PlayerTrack(
                trackId: appTrackID,
                kind: .sub,
                title: track.name,
                lang: track.language,
                codec: track.codec,
                audioChannelCount: nil,
                bitrate: nil,
                isDefault: track.isDefault,
                isForced: track.isForced,
                isHearingImpaired: track.isHearingImpaired,
                isExternal: track.isExternal,
                isSelected: engine.activeSubtitleTrackIndex == track.id,
                ffIndex: track.isExternal ? nil : (track.sourceStreamIndex ?? track.id),
                srcId: track.isExternal ? SubtitleTrackIdSpace.sidecarIndex(from: appTrackID) : nil,
                embeddedTitle: track.embeddedTitle
            )
        }
        let lazySidecarRows = Self.siloSidecarRows(lazySubtitleSidecars.filter {
            !vividPlaybackController.containsSubtitle(appTrackID: $0.key)
        }, embedded: siloEmbeddedSubtitleRows)
        let publishedSubtitleTracks = Self.orderedSiloEmbeddedRows(
            vividSubtitleTracks + lazySidecarRows, embedded: siloEmbeddedSubtitleRows)
        // Bitmap tracks an Emby or Jellyfin transcode can draw in come last,
        // so a text track in the same language wins an automatic pick.
        subtitleTracks = publishedSubtitleTracks + refreshServerBurnInRows()
        if Self.recordsFileSubtitleInventory(
            sessionReady: engine.isSessionReady,
            playsStoredFile: vividPlaybackController.activeSpec?.playsStoredFile
        ), let context = openSubtitleContext {
            LucidSubtitleInventory.shared.record(
                contentID: context.contentID,
                fileID: currentSelectedVersion?.fileId,
                tracks: publishedSubtitleTracks
            )
        }
        chapters = engine.mediaChapters.map { chapter in
            PlayerChapterInfo(index: chapter.id, title: chapter.name, time: chapter.startSeconds)
        }

        selectedAudioId = Self.publishedAudioRowID(
            playing: playingAudioRowID,
            current: selectedAudioId,
            rows: audioTracks,
            handOffEngaged: vividPlaybackController.isAirPlayHandOffEngaged
        )
        selectedSubtitleId = engine.activeSubtitleTrackIndex.map {
            vividPlaybackController.appSubtitleID(forVividID: $0)
        }

        // The inventory arrives mid-startup, so a deferred pick applied now
        // would reach the engine before its decode route exists. It's held
        // until the load is established; `loadVivid` calls this again then.
        let loadIsEstablished = isVividLoadEstablished
        reassertServerBurnedInSubtitle(loadIsEstablished: loadIsEstablished)
        applyPendingAudioPick(from: vividAudioTracks, loadIsEstablished: loadIsEstablished)
        applyPendingSubtitlePick(
            from: vividSubtitleTracks,
            published: publishedSubtitleTracks,
            loadIsEstablished: loadIsEstablished
        )

        // Reassert even when the engine publishes the same synthetic ID: a
        // Silo replan can change the file behind a reused ID, and the current
        // plan's URL, not ID equality, decides.
        if let pendingTrackID = pendingSidecarSubtitleTrackId,
           loadIsEstablished,
           subtitleTracks.contains(where: { $0.trackId == pendingTrackID }) {
            pendingSidecarSubtitleTrackId = nil
            selectedSubtitleId = pendingTrackID
            applySubtitleTrackSelection(pendingTrackID, reason: "restored_sidecar_selection")
        }
        if let pendingTrackID = pendingServerRenderedSubtitleTrackId,
           subtitleTracks.contains(where: { $0.trackId == pendingTrackID }) {
            pendingServerRenderedSubtitleTrackId = nil
            selectedSubtitleId = pendingTrackID
        }
        applyAutoSubtitlePreferencesIfNeeded()
        remoteSubtitlesDidChange()
    }

    /// The picker row of the audio that's playing: the engine's selected
    /// track, or the plan's row when the picker lists the catalogue. An engine
    /// id is never read against catalogue rows, where it would tick whichever
    /// row happened to share its number.
    var playingAudioRowID: Int64? {
        audioTracksAreCatalogueRows
            ? audioTracks.first(where: \.isSelected)?.trackId
            : vividPlaybackController.engine.activeAudioTrackIndex.map(Int64.init)
    }

    /// The audio row an inventory change publishes as selected. During an
    /// AirPlay hand-off the receiver plays the viewer's pick while Lucid keeps
    /// the track it had, so a pick that still names a row is kept: replacing
    /// it with the playing row would tick the wrong track and send the wrong
    /// one back to Lucid when it takes the title back.
    static func publishedAudioRowID(
        playing: Int64?,
        current: Int64?,
        rows: [PlayerTrack],
        handOffEngaged: Bool
    ) -> Int64? {
        if handOffEngaged, let current, rows.contains(where: { $0.trackId == current }) {
            return current
        }
        return playing
    }

    /// Applies the held audio pick once the engine lists a matching track.
    /// Catalogue rows are picker state for server replans and transcode
    /// reloads: the server already sent the chosen audio as the stream's only
    /// track, so there's nothing to apply and no engine id to publish as the
    /// selection.
    private func applyPendingAudioPick(from vividAudioTracks: [PlayerTrack], loadIsEstablished: Bool) {
        guard !audioTracksAreCatalogueRows,
              let wantedIndex = pendingAudioFfIndex,
              let match = vividAudioTracks.first(where: { audioSelectionIndex(for: $0) == wantedIndex }) else {
            return
        }
        switch DeferredTrackSelectionGate.outcome(
            isLoadEstablished: loadIsEstablished,
            engineAlreadyMatches: vividPlaybackController.engine.activeAudioTrackIndex.map(Int64.init) == match.trackId
        ) {
        case .deferUntilEstablished:
            break
        case .adoptWithoutEngineCall:
            pendingAudioFfIndex = nil
            selectedAudioId = match.trackId
        case .applyToEngine:
            pendingAudioFfIndex = nil
            selectedAudioId = match.trackId
            applyAudioTrackSelection(match.trackId, reason: "pending_audio_index")
        }
    }

    /// Applies the held subtitle pick: Off (a negative index), an embedded
    /// stream by its FFmpeg index, or for Emby and Jellyfin a server file by
    /// its stream index.
    private func applyPendingSubtitlePick(
        from vividSubtitleTracks: [PlayerTrack],
        published publishedSubtitleTracks: [PlayerTrack],
        loadIsEstablished: Bool
    ) {
        guard let wantedIndex = pendingSubtitleFfIndex else { return }
        let engine = vividPlaybackController.engine
        if wantedIndex < 0 {
            switch DeferredTrackSelectionGate.outcome(
                isLoadEstablished: loadIsEstablished,
                engineAlreadyMatches: engine.activeSubtitleTrackIndex == nil
            ) {
            case .deferUntilEstablished:
                break
            case .adoptWithoutEngineCall:
                pendingSubtitleFfIndex = nil
                selectedSubtitleId = nil
            case .applyToEngine:
                pendingSubtitleFfIndex = nil
                selectedSubtitleId = nil
                applySubtitleTrackSelection(nil, reason: "pending_subtitle_off")
            }
        } else if let match = vividSubtitleTracks.first(where: { $0.ffIndex == wantedIndex }) {
            // The engine selects an embedded stream by its own ID, but under a
            // Silo plan the published row for it lives in the plan's sidecar
            // ID space. Publishing the engine ID would leave the picker with
            // nothing ticked and no combined index for the next replan.
            let publishedTrackID = publishedSubtitleTracks.first { $0.ffIndex == wantedIndex }?.trackId
                ?? match.trackId
            switch DeferredTrackSelectionGate.outcome(
                isLoadEstablished: loadIsEstablished,
                engineAlreadyMatches: engine.activeSubtitleTrackIndex == wantedIndex
            ) {
            case .deferUntilEstablished:
                break
            case .adoptWithoutEngineCall:
                pendingSubtitleFfIndex = nil
                selectedSubtitleId = publishedTrackID
            case .applyToEngine:
                pendingSubtitleFfIndex = nil
                selectedSubtitleId = publishedTrackID
                applySubtitleTrackSelection(match.trackId, reason: "pending_subtitle_index")
            }
        } else if let trackID = Self.siloEmbeddedSubtitleTrackID(streamIndex: wantedIndex, in: siloEmbeddedSubtitleStreams),
                  publishedSubtitleTracks.contains(where: { $0.trackId == trackID }) {
            // The stream isn't in what the engine opened (a Silo HLS stream
            // or remux), but Silo serves it as a file. Choosing that file is
            // the same pick, and it's fetched now.
            switch DeferredTrackSelectionGate.outcome(
                isLoadEstablished: loadIsEstablished,
                engineAlreadyMatches: selectedSubtitleId == trackID
                    && vividPlaybackController.containsSubtitle(appTrackID: trackID)
            ) {
            case .deferUntilEstablished:
                break
            case .adoptWithoutEngineCall:
                pendingSubtitleFfIndex = nil
            case .applyToEngine:
                pendingSubtitleFfIndex = nil
                selectedSubtitleId = trackID
                applySubtitleTrackSelection(trackID, reason: "pending_subtitle_embedded_file")
            }
        } else if activePreparedProtocolV3 == nil, let sidecar = vividSubtitleTracks.first(where: {
            $0.isExternal && SubtitleTrackIdSpace.isSidecar($0.trackId) && $0.srcId == wantedIndex
        }) {
            // An Emby or Jellyfin stream index can name a server subtitle file
            // rather than a container stream.
            switch DeferredTrackSelectionGate.outcome(
                isLoadEstablished: loadIsEstablished,
                engineAlreadyMatches: selectedSubtitleId == sidecar.trackId
            ) {
            case .deferUntilEstablished:
                break
            case .adoptWithoutEngineCall:
                pendingSubtitleFfIndex = nil
            case .applyToEngine:
                pendingSubtitleFfIndex = nil
                selectedSubtitleId = sidecar.trackId
                applySubtitleTrackSelection(sidecar.trackId, reason: "pending_subtitle_sidecar")
            }
        }
    }
}
