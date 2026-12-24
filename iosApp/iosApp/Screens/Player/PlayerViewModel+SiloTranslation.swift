import Foundation
import OSLog

/// Translated subtitles from a Silo server, in the player.
///
/// The Translate menu lists the plan's text subtitle tracks. Picking one
/// asks Silo to translate it for this playback session, adds a live track
/// that fills in as Silo sends lines over the realtime channel, and shows
/// it. Playback isn't paused. When Silo finishes, the subtitle it stored
/// takes the live track's place. Emby, Jellyfin, downloads and an AirPlay
/// hand-off have no Translate menu.
///
/// Silo sends lines only to the session that started the job, so after a
/// replacement load (a quality change, a seek that reloads) the live track
/// keeps what it has and the job is followed by asking for its state.
extension PlayerViewModel {
    // MARK: - Availability

    /// Asks the Silo server whether translation is on, once per player. An
    /// answer that didn't arrive is asked for again with the next load.
    func refreshSiloTranslationAvailability() {
        guard siloTranslationEnabled == nil, siloTranslationStatusTask == nil, !isDisposed else { return }
        siloTranslationStatusTask = Task { @MainActor [weak self] in
            var enabled: Bool?
            do {
                enabled = try await VividAPI.shared.siloSubtitleTranslationStatus()?.enabled ?? false
            } catch {
                enabled = SiloSubtitleTranslation.enabledAfterStatusFailure(error)
            }
            guard let self, !Task.isCancelled else { return }
            siloTranslationStatusTask = nil
            siloTranslationEnabled = enabled
        }
    }

    /// The tracks the Translate menu offers. Empty, which hides the menu,
    /// unless a Silo session is streaming and its server translates.
    var siloTranslationSources: [SiloSubtitleTranslation.Source] {
        guard siloTranslationEnabled == true, !isDisposed, lazySubtitleSidecarRequest != nil,
              activePlaybackSessionId != nil, let plan = activePreparedProtocolV3?.plan else { return [] }
        #if os(iOS)
        // An AirPlay receiver shows only the server's subtitles.
        guard !vividPlaybackController.isAirPlayHandOffEngaged else { return [] }
        #endif
        return SiloSubtitleTranslation.sources(in: plan.subtitle.inventory)
    }

    /// The language the Translate menu is set to: the last one chosen in
    /// this player, otherwise the Subtitles language setting or Vivid's own
    /// language.
    var siloTranslationTargetLanguage: String {
        get {
            siloTranslationLanguageChoice ?? SiloSubtitleTranslation.defaultTargetLanguage(
                followsSystemCaptions: settings.subtitleMatchesSystemAppearance,
                systemLanguages: settings.subtitleSystemSelectionPreferences.preferredLanguages,
                preferredSubtitleLanguage: settings.preferredSubtitleLanguage,
                appLanguage: Locale.current.language.languageCode?.identifier ?? "en"
            )
        }
        set { siloTranslationLanguageChoice = newValue }
    }

    /// The languages the Translate menu lists.
    var siloTranslationLanguageOptions: [PlaybackLanguageOption] {
        PlaybackLanguageOption.options(for: .playbackSubtitleLanguage, currentValue: siloTranslationTargetLanguage)
            .filter { $0.code != PlaybackPrefSentinel.originalLanguage }
    }

    /// The second line of the live track's row while Silo translates, nil
    /// for every other row and once Silo has finished.
    func siloTranslationProgressLabel(for trackID: Int64) -> String? {
        guard trackID == SiloSubtitleTranslation.liveTrackID, let session = siloTranslation,
              !session.isFinishing else { return nil }
        return SiloSubtitleTranslation.progressLabel(percent: session.percent)
    }

    // MARK: - Starting

    /// Asks Silo to translate `source` into the menu's language and shows
    /// the live track. A translation already under way is left to finish on
    /// the server, where its subtitle is stored and offered as usual.
    func startSiloSubtitleTranslation(from source: SiloSubtitleTranslation.Source) {
        guard let plan = activePreparedProtocolV3?.plan, let sessionID = activePlaybackSessionId,
              siloTranslationSources.contains(source) else { return }
        let language = siloTranslationTargetLanguage
        // The subtitle to go back to if this fails: never a live track. A
        // stored subtitle and one of the file's own streams are also kept by
        // what they are, because a reload can list them at another row.
        var session: SiloSubtitleTranslation.Session
        if viewerSubtitleId == SiloSubtitleTranslation.liveTrackID, let running = siloTranslation {
            session = SiloSubtitleTranslation.Session(
                fileID: plan.effectiveMediaFileId, targetLanguage: language,
                previousSubtitleID: running.previousSubtitleID,
                previousStoredSubtitleID: running.previousStoredSubtitleID,
                previousStreamIndex: running.previousStreamIndex)
        } else {
            let previous = viewerSubtitleId
            session = SiloSubtitleTranslation.Session(
                fileID: plan.effectiveMediaFileId, targetLanguage: language, previousSubtitleID: previous,
                previousStoredSubtitleID: previous.flatMap { lazySubtitleSidecars[$0] }
                    .flatMap { ServerSubtitleSidecars.storedSubtitleID(in: $0.url) },
                previousStreamIndex: previous.flatMap { siloEmbeddedSubtitleStreams[$0] })
        }
        endSiloTranslation()
        siloTranslation = session
        mountSiloTranslationTrack()
        if let row = subtitleTracks.first(where: { $0.trackId == SiloSubtitleTranslation.liveTrackID }) {
            selectSubtitle(row)
        }
        showNotice(
            title: String(localized: "Translating subtitles"),
            message: String(localized: "Lines near where you’re watching appear first."),
            tone: .info,
            duration: 5
        )
        let request = SiloSubtitleTranslation.StartRequest(
            fileID: plan.effectiveMediaFileId, source: source, targetLanguage: language,
            sessionID: sessionID, position: currentTime)
        let generation = siloTranslationGeneration
        siloTranslationTask = Task { @MainActor [weak self] in
            do {
                let response = try await VividAPI.shared.siloStartSubtitleTranslation(request)
                guard let self, !Task.isCancelled, siloTranslationGeneration == generation else { return }
                guard let job = response?.job, job.jobID != nil, var session = siloTranslation else {
                    failSiloTranslation(startFailure: .unavailable)
                    return
                }
                let changes = session.begin(job)
                siloTranslation = session
                for change in changes { applySiloTranslationChange(change) }
                await followSiloTranslationJob(generation: generation)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled, siloTranslationGeneration == generation else { return }
                Self.logger.warning("[CMP-SUB] subtitle translation didn't start: \(String(describing: error), privacy: .public)")
                failSiloTranslation(startFailure: SiloSubtitleTranslation.StartFailure(error))
            }
        }
    }

    /// Adds the live track to the engine with the lines so far.
    private func mountSiloTranslationTrack() {
        guard let session = siloTranslation,
              let placeholder = URL(string: "vivid-live-translation://\(session.fileID)") else { return }
        let id = SiloSubtitleTranslation.liveTrackID
        vividPlaybackController.addLiveSubtitleTrack(
            ExternalSubtitleTrack(url: placeholder, language: session.targetLanguage), appTrackID: id)
        vividPlaybackController.setLiveSubtitleCues(session.cues, appTrackID: id)
        adoptVividInventory()
    }

    // MARK: - Following

    @MainActor
    func handleSiloTranslationEvent(_ name: PlaybackRealtimeEventName, payload: PlaybackRealtimePayload) {
        guard var session = siloTranslation,
              let event = SiloSubtitleTranslation.event(name, payload: payload, fileID: session.fileID) else { return }
        let change = session.apply(event)
        siloTranslation = session
        applySiloTranslationChange(change)
    }

    private func applySiloTranslationChange(_ change: SiloSubtitleTranslation.Session.Change) {
        switch change {
        case .none, .progress:
            break
        case .lines:
            guard let session = siloTranslation else { return }
            vividPlaybackController.setLiveSubtitleCues(session.cues, appTrackID: SiloSubtitleTranslation.liveTrackID)
        case .completed(_, let track):
            if let track, let request = lazySubtitleSidecarRequest, let plan = activePreparedProtocolV3?.plan,
               track.source == "downloaded",
               offerSiloSidecar(track, request: request, nativeApiMajor: plan.nativeApiMajor) {
                openedSource?.addedSubtitles.append(track)
                adoptVividInventory()
            }
            adoptSiloTranslationResult()
        case .failed(let message):
            Self.logger.warning("[CMP-SUB] subtitle translation failed: \(message ?? "no reason", privacy: .public)")
            let reason = message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            failSiloTranslation(message: reason.isEmpty
                ? String(localized: "The server couldn’t finish the translation. Try again.")
                : reason)
        }
    }

    /// How often the job is asked for its state.
    private static let siloTranslationJobInterval: Duration = .seconds(5)
    /// How long a finished translation's stored subtitle is waited for
    /// before a live track with no lines is given up.
    private static let siloTranslationResultWait: Duration = .seconds(20)

    /// Asks Silo for the job's state until it ends: its progress and how it
    /// ended. Events usually say first; this covers a replacement load and a
    /// dropped channel, and for a job another session started, which sends
    /// this one no lines, it's all the row has until the stored subtitle
    /// arrives. A read that fails (offline, a timeout, a busy or
    /// restarting server) is simply asked again, because the job carries on
    /// at the server and its lines may still be arriving. Only Silo saying
    /// it no longer has the job (404) ends it: a live track with lines
    /// stays, and an empty one fails.
    private func followSiloTranslationJob(generation: UInt64) async {
        while siloTranslationGeneration == generation, let session = siloTranslation, !session.isFinishing,
              let jobID = session.jobID {
            try? await Task.sleep(for: Self.siloTranslationJobInterval)
            guard !Task.isCancelled, siloTranslationGeneration == generation else { return }
            let job: SiloSubtitleTranslation.Job
            do {
                // Nil: the account is no longer this Silo server's, which
                // ends it like a job Silo no longer has.
                guard let answer = try await VividAPI.shared.siloSubtitleTranslationJob(id: jobID) else {
                    throw HTTPError.http(statusCode: 404, body: nil)
                }
                job = answer.job
            } catch HTTPError.http(let statusCode, _) where statusCode == 404 {
                guard !Task.isCancelled, siloTranslationGeneration == generation, var current = siloTranslation else { return }
                if current.cues.isEmpty {
                    failSiloTranslation(message: String(localized: "The server couldn’t finish the translation. Try again."))
                } else {
                    current.jobLost()
                    siloTranslation = current
                }
                return
            } catch {
                continue
            }
            guard !Task.isCancelled, siloTranslationGeneration == generation, var current = siloTranslation else { return }
            let change = current.apply(job)
            siloTranslation = current
            applySiloTranslationChange(change)
        }
        // Finished, but the stored subtitle isn't listed yet: Silo announces
        // it to everyone watching the file. A live track with lines stays
        // either way; an empty one has nothing to show.
        try? await Task.sleep(for: Self.siloTranslationResultWait)
        await siloTranslationResultTimedOut(generation: generation)
    }

    func siloTranslationResultTimedOut(generation: UInt64) async {
        // A slow reset can consume the whole wait. Restoration may
        // already have finished while its stored file is still loading.
        while openedSource?.restoringSubtitles == true || openedSource?.waitingForResetTranslation == true {
            guard !Task.isCancelled, siloTranslationGeneration == generation else { return }
            try? await Task.sleep(for: .milliseconds(200))
        }
        guard !Task.isCancelled, siloTranslationGeneration == generation,
              let session = siloTranslation, session.isFinishing, session.cues.isEmpty else { return }
        let wasShowing = selectedSubtitleId == SiloSubtitleTranslation.liveTrackID
        let isListed = siloTranslationStoredRow(of: session) != nil
        endSiloTranslation()
        if wasShowing { restorePreviousSubtitle(of: session) }
        // A listed subtitle that couldn't be fetched is there to pick again.
        guard !isListed else { return }
        showNotice(
            title: String(localized: "Subtitles translated"),
            message: String(localized: "The translated subtitle will be listed the next time this plays."),
            tone: .info,
            duration: 6
        )
    }

    // MARK: - Finishing

    /// Moves from the live track to the subtitle Silo stored, once that
    /// subtitle has a row. Runs when Silo finishes and again whenever a
    /// stored subtitle is offered, by an event or a new plan.
    ///
    /// While the live track is showing, the stored subtitle's file is
    /// fetched first and the switch waits for it, so the lines on screen
    /// don't blank while it loads. If it can't be fetched the live track
    /// stays. A viewer who picked another subtitle, or Off, keeps that
    /// choice: the live track just goes.
    func adoptSiloTranslationResult() {
        // An opening engine has no selection yet. Restoration remounts
        // the live track and checks the viewer's choice again.
        guard openedSource?.restoringSubtitles != true else { return }
        guard let session = siloTranslation, session.isFinishing,
              let row = siloTranslationStoredRow(of: session) else { return }
        guard session.showsLiveTrack, selectedSubtitleId == SiloSubtitleTranslation.liveTrackID else {
            endSiloTranslation()
            return
        }
        let trackID = row.trackId
        if vividPlaybackController.hasLoadedExternalSubtitle(appTrackID: trackID) {
            // The same translation from its stored file, not a new pick.
            let picks = subtitlePickCount
            selectSubtitle(row)
            subtitlePickCount = picks
            endSiloTranslation()
            return
        }
        guard siloTranslationHandoffTask == nil, let sidecar = lazySubtitleSidecars[trackID] else { return }
        vividPlaybackController.addExternalSubtitleTrack(sidecar, appTrackID: trackID)
        adoptVividInventory()
        let generation = siloTranslationGeneration
        siloTranslationHandoffTask = Task { @MainActor [weak self] in
            for _ in 0..<Self.siloTranslationHandoffChecks {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, !Task.isCancelled, siloTranslationGeneration == generation else { return }
                // A file that failed is forgotten, and offered again.
                guard vividPlaybackController.containsSubtitle(appTrackID: trackID) else { break }
                if vividPlaybackController.hasLoadedExternalSubtitle(appTrackID: trackID) {
                    siloTranslationHandoffTask = nil
                    adoptSiloTranslationResult()
                    return
                }
            }
            guard let self, !Task.isCancelled, siloTranslationGeneration == generation else { return }
            siloTranslationHandoffTask = nil
        }
    }

    /// How many times, 200 ms apart, the stored subtitle's file is checked
    /// for before the live track is left in place.
    private static let siloTranslationHandoffChecks = 100

    /// The row of the stored subtitle a finished translation named, once
    /// this load lists it.
    private func siloTranslationStoredRow(of session: SiloSubtitleTranslation.Session) -> PlayerTrack? {
        guard let storedID = session.storedSubtitleID,
              let trackID = ServerSubtitleSidecars.sidecarTrackID(storedSubtitleID: storedID, in: lazySubtitleSidecars)
        else { return nil }
        return subtitleTracks.first { $0.trackId == trackID }
    }

    private func failSiloTranslation(startFailure: SiloSubtitleTranslation.StartFailure) {
        switch startFailure {
        case .limitReached:
            failSiloTranslation(message: String(localized: "This server’s translation limit has been reached. Try again later."))
        case .unavailable:
            // Asked again with the next load, in case it was turned off.
            siloTranslationEnabled = nil
            failSiloTranslation(message: String(localized: "Subtitle translation isn’t available on this server right now."))
        case .other:
            failSiloTranslation(message: String(localized: "The server didn’t start the translation. Try again."))
        }
    }

    /// Ends a failed translation: the live track goes and a notice says why.
    /// If the live track was still showing, the subtitle that showed before
    /// it comes back; another pick the viewer made since is left alone.
    private func failSiloTranslation(message: String) {
        guard let session = siloTranslation else { return }
        let wasShowing = selectedSubtitleId == SiloSubtitleTranslation.liveTrackID
        endSiloTranslation()
        if wasShowing { restorePreviousSubtitle(of: session) }
        showNotice(
            title: String(localized: "Couldn’t translate subtitles"),
            message: message,
            tone: .warning,
            duration: 7
        )
    }

    /// Puts back the subtitle that showed before a translation, when this
    /// load still lists it. A stored subtitle is found by its stored ID and
    /// one of the file's own streams by its stream index, since a reload
    /// can list either at another row; anything else by its row.
    private func restorePreviousSubtitle(of session: SiloSubtitleTranslation.Session) {
        var row: PlayerTrack?
        if let storedID = session.previousStoredSubtitleID {
            let trackID = ServerSubtitleSidecars.sidecarTrackID(storedSubtitleID: storedID, in: lazySubtitleSidecars)
            row = subtitleTracks.first { $0.trackId == trackID }
        } else if let streamIndex = session.previousStreamIndex {
            row = siloEmbeddedSubtitleRow(streamIndex: streamIndex)
                ?? subtitleTracks.first { !$0.isExternal && !SubtitleTrackIdSpace.isSidecar($0.trackId) && $0.ffIndex == streamIndex }
        } else if let trackID = session.previousSubtitleID {
            row = subtitleTracks.first { $0.trackId == trackID }
        }
        guard let row, isServerBurnInRow(row.trackId) || isSelectableSubtitle(row) else { return }
        let picks = subtitlePickCount
        selectSubtitle(row)
        subtitlePickCount = picks
    }

    /// Forgets the translation and takes its live track away. The job, if
    /// Silo is still running it, carries on there. `updatingTracks` is false
    /// when the load is going too.
    func endSiloTranslation(updatingTracks: Bool = true) {
        siloTranslationGeneration &+= 1
        siloTranslationTask?.cancel()
        siloTranslationTask = nil
        siloTranslationHandoffTask?.cancel()
        siloTranslationHandoffTask = nil
        guard siloTranslation != nil else { return }
        siloTranslation = nil
        guard updatingTracks else { return }
        vividPlaybackController.removeLiveSubtitleTrack(appTrackID: SiloSubtitleTranslation.liveTrackID)
        adoptVividInventory()
    }

    // MARK: - Loads

    /// After a load: a translation for the file that's playing again gets
    /// its live track back, with the lines it has, and shows it if it was
    /// showing. Any other load ends it.
    func restoreSiloTranslationAfterLoad(prepared: PreparedPlayback) {
        if prepared.protocolV3 != nil, lazySubtitleSidecarRequest != nil { refreshSiloTranslationAvailability() }
        guard let session = siloTranslation else { return }
        guard let plan = prepared.protocolV3?.plan, plan.effectiveMediaFileId == session.fileID,
              lazySubtitleSidecarRequest != nil else {
            endSiloTranslation(updatingTracks: false)
            return
        }
        mountSiloTranslationTrack()
        if session.showsLiveTrack {
            selectedSubtitleId = SiloSubtitleTranslation.liveTrackID
            applySubtitleTrackSelection(SiloSubtitleTranslation.liveTrackID, reason: "restored_silo_translation")
        }
        // The new plan may already list the stored subtitle.
        adoptSiloTranslationResult()
    }
}
