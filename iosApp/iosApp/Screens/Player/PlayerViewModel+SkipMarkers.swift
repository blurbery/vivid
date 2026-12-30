import Foundation
import OSLog

/// Recap, intro and credits markers, and their skips.
///
/// The selected file's own markers from the server are published first, so a
/// prompt is there straight away. A download publishes the markers saved in
/// its manifest (intro, credits and recap) and stops there, with no public lookup. While the Intro & Credit Skipper is on, an
/// episode's TheIntroDB markers then take priority, IntroDB fills any kind
/// TheIntroDB lacks, and the server's markers only fill what neither has.
/// With it off, only the server's markers are used. Each lookup is fenced to
/// the playback session, item and file it started for, and none of them ever
/// blocks playback. Automatic skips happen at most once per session, file and
/// marker range: the intro (or recap) after a five-second countdown the viewer
/// can cancel, credits straight away.
extension PlayerViewModel {
    // MARK: - Loading markers

    /// Re-reads markers after the Intro & Credit Skipper setting changes.
    func refreshIntroDBPreference() {
        if let detail = currentWatchDetail {
            loadVividMarkers(for: detail)
        } else {
            updateIntroDBSegments(nil)
        }
    }

    func loadVividMarkers(for detail: WatchDetail) {
        introDBLookupTask?.cancel()
        updateIntroDBSegments(nil)
        // Only the selected file's markers, never another edition's
        // item-level ones. They stay up if a public lookup fails. A download
        // carries the markers saved in its manifest.
        let serverMarkers = VividIntroDBClient.Segments(
            imdb_id: "", season: detail.seasonNumber ?? 0, episode: detail.episodeNumber ?? 0,
            intro: .init(range: currentSelectedVersion?.intro),
            outro: .init(range: currentSelectedVersion?.credits),
            recap: .init(range: currentSelectedVersion?.recap))
        updateIntroDBSegments(serverMarkers)
        // A download plays without the network, so it never asks the public
        // services, even when the device happens to be online.
        guard offlinePlaybackContext == nil else { return }
        guard VividSkipSource.isEnabled, detail.type == "episode" else { return }
        guard let seriesID = detail.seriesId,
              let season = detail.seasonNumber, let episode = detail.episodeNumber else {
            Self.logger.info("[CMP-MARKERS] public lookup skipped: the episode has no series, season or episode number")
            return
        }
        let sessionID = activePlaybackSessionId
        let fileID = currentSelectedVersion?.fileId
        introDBLookupTask = Task { @MainActor [weak self] in
            /// Still enabled, and still the session, item and file the
            /// lookup started for.
            @MainActor func isCurrent(_ model: PlayerViewModel) -> Bool {
                guard !Task.isCancelled, VividSkipSource.isEnabled,
                      model.activePlaybackSessionId == sessionID,
                      model.currentWatchDetail?.contentId == detail.contentId,
                      model.currentSelectedVersion?.fileId == fileID else { return false }
                return true
            }
            do {
                // The series' identity, never an episode-level TMDB ID.
                let series = try await MetadataRequestPool.shared.itemDetail(contentId: seriesID)
                try Task.checkCancellation()
                // Read now, as the length can arrive while the series loads.
                guard let fileDuration = self.flatMap({ isCurrent($0) ? $0.duration : nil }) else { return }
                let imdb = series.imdbId ?? ""
                let identity = VividIntroDBClient.Episode(imdbID: imdb, season: season, episode: episode,
                                                          tmdbID: series.tmdbId.flatMap(Int.init),
                                                          durationSeconds: fileDuration)
                guard identity.theIntroDBIdentifier != nil else {
                    Self.logger.info("[CMP-MARKERS] public lookup skipped: the series has no TMDB or IMDb ID")
                    return
                }
                // TheIntroDB first; its result is published straight away,
                // over the server's markers.
                let theIntroDB = await Self.publicMarkers("TheIntroDB") {
                    try await VividIntroDBClient.shared.theIntroDBSegments(for: identity)
                }
                let fetched = VividIntroDBClient.Segments(
                    imdb_id: imdb, season: season, episode: episode,
                    intro: nil, outro: nil, tmdb_id: identity.tmdbID
                ).fillingMissing(from: theIntroDB)
                guard let self, isCurrent(self) else { return }
                self.updateIntroDBSegments(Self.preferring(fetched, over: serverMarkers))
                // IntroDB only fills what TheIntroDB lacks, so a slow or
                // failed lookup never delays a prompt that's already there.
                guard fetched.intro == nil || fetched.outro == nil || fetched.recap == nil else { return }
                let gaps = await Self.publicMarkers("IntroDB") {
                    try await VividIntroDBClient.shared.introDBSegments(for: identity)
                }
                guard isCurrent(self),
                      let gaps, gaps.intro != nil || gaps.outro != nil || gaps.recap != nil else { return }
                self.updateIntroDBSegments(Self.preferring(fetched.fillingMissing(from: gaps), over: serverMarkers))
            } catch is CancellationError {
                // A newer item or setting change took over.
            } catch {
                // The series lookup failed. Missing markers never block
                // playback. Only the error's type is logged, never its text,
                // which can name the server.
                Self.logger.info("[CMP-MARKERS] series lookup failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    /// One public service's markers, or nil when it has none or fails. A
    /// failure (other than cancellation) logs the service and the error's
    /// type, never its text; a service with no markers answers nil itself.
    static func publicMarkers(
        _ service: String,
        _ lookup: () async throws -> VividIntroDBClient.Segments?
    ) async -> VividIntroDBClient.Segments? {
        do {
            return try await lookup()
        } catch is CancellationError {
            return nil
        } catch {
            // A cancelled task's request fails with URLError, not a
            // CancellationError, and isn't a service failure.
            guard !Task.isCancelled else { return nil }
            logger.info("[CMP-MARKERS] \(service, privacy: .public) lookup failed: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }

    /// The looked-up markers, with any kind they lack taken from the
    /// server's markers for the selected file.
    static func preferring(_ lookedUp: VividIntroDBClient.Segments,
                           over server: VividIntroDBClient.Segments) -> VividIntroDBClient.Segments {
        VividIntroDBClient.Segments(
            imdb_id: lookedUp.imdb_id, season: lookedUp.season, episode: lookedUp.episode,
            intro: lookedUp.intro ?? server.intro, outro: lookedUp.outro ?? server.outro,
            recap: lookedUp.recap ?? server.recap, tmdb_id: lookedUp.tmdb_id)
    }

    /// Publishes a lookup's markers. The raw segments are kept so they can be
    /// resolved again once the engine reports a finite duration, because a
    /// fast or cached lookup can finish before probing does.
    func updateIntroDBSegments(_ segments: VividIntroDBClient.Segments?) {
        loadedIntroDBSegments = segments
        publishMarkerRanges(from: segments)
    }

    /// Resolves the kept segments against a new duration.
    func applyLoadedIntroDBSegments() {
        guard let segments = loadedIntroDBSegments else { return }
        publishMarkerRanges(from: segments)
    }

    private func publishMarkerRanges(from segments: VividIntroDBClient.Segments?) {
        let recap = segments?.recap?.range(duration: duration)
        let intro = segments?.intro?.range(duration: duration)
        carrySkipState(across: [(recapRange, recap), (introRange, intro)])
        recapRange = recap
        applyMarkerRanges(intro: intro, credits: segments.flatMap(plausibleCredits(from:)))
    }

    /// Keeps what has happened to an intro or recap when a lookup gives it
    /// slightly different times. Overlapping ranges are the same marker, so a
    /// running countdown carries on, a cancelled one stays cancelled, and one
    /// already skipped isn't skipped again unless the new times add more than
    /// a countdown's worth. Ranges that don't overlap are different markers,
    /// and the new one starts afresh.
    ///
    /// The keys don't say which kind they're for, so every move is worked out
    /// from the old ranges before any key changes.
    private func carrySkipState(across corrections: [(old: TimeRange?, new: TimeRange?)]) {
        var moves: [String: (key: String, added: Double)] = [:]
        for case let (old?, new?) in corrections where new.start < old.end && old.start < new.end {
            guard let oldKey = currentIntroSkipKey(for: old), let newKey = currentIntroSkipKey(for: new),
                  moves[oldKey] == nil else { continue }
            moves[oldKey] = (newKey, new.end - old.end)
        }
        if let move = pendingAutoSkipIntroKey.flatMap({ moves[$0] }) { pendingAutoSkipIntroKey = move.key }
        if let move = autoSkipIntroCancelledKey.flatMap({ moves[$0] }) { autoSkipIntroCancelledKey = move.key }
        if let move = autoSkippedIntroKey.flatMap({ moves[$0] }),
           move.added <= Double(Self.introAutoSkipCountdownDefaultSeconds) { autoSkippedIntroKey = move.key }
    }

    /// The chosen credits, or the selected file's own when a looked-up
    /// marker starts in the first half and is taken to be wrong.
    private func plausibleCredits(from segments: VividIntroDBClient.Segments) -> TimeRange? {
        let candidates = [segments.outro?.range(duration: duration),
                          VividIntroDBClient.Segment(range: currentSelectedVersion?.credits)?.range(duration: duration)]
        for case let range? in candidates {
            if CreditsPlausibility.isPlausible(range, duration: duration) { return range }
            Self.logger.info(
                "[CMP-MARKERS] credits ignored: start=\(range.start, privacy: .public) is in the first half of duration=\(self.duration, privacy: .public)"
            )
        }
        return nil
    }

    private func applyMarkerRanges(intro: TimeRange?, credits: TimeRange?) {
        introRange = validTimeRange(intro)
        creditsRange = validTimeRange(credits)
        if let introRange {
            Self.logger.info(
                "[CMP-MARKERS] intro range active start=\(introRange.start, privacy: .public) end=\(introRange.end, privacy: .public)"
            )
        }
        if let creditsRange {
            Self.logger.info(
                "[CMP-MARKERS] credits range active start=\(creditsRange.start, privacy: .public) end=\(creditsRange.end, privacy: .public)"
            )
        }
        autoSkipIntroIfNeeded(at: currentTime)
        autoSkipCreditsIfNeeded(at: currentTime)
    }

    private func validTimeRange(_ range: TimeRange?) -> TimeRange? {
        guard let range,
              range.start.isFinite,
              range.end.isFinite,
              range.start >= 0,
              range.end > range.start else {
            return nil
        }
        return range
    }

    // MARK: - Automatic intro skip

    /// True during a playback hold (a call, Siri, an alarm, lost
    /// headphones). No automatic skip happens then: the viewer isn't
    /// watching the countdown they could cancel, and a credits skip can end
    /// the item. The skip is only put off, as the playhead stays in the
    /// marker until the viewer plays again.
    private var playbackHoldDefersAutomaticSkips: Bool {
        !VividPlaybackHold.shared.permitsPlay(.automatic)
    }

    /// True while the viewer has paused, or is scrubbing, choosing a time or
    /// holding to seek. An automatic skip would then move a paused picture or
    /// drop the time being chosen, so it is put off as during a hold. In
    /// Live's preview the countdown can't be seen, so nothing skips there.
    private var viewerDefersAutomaticSkips: Bool {
        programme?.isPreview == true || !vividPlaybackController.isPlaybackWanted || isScrubbing || isHoldSeeking
    }

    /// The switch for the marker the playhead is in: a recap has its own.
    private var autoSkipsActiveMarker: Bool {
        isRecapSkipActive ? settings.autoSkipRecap : settings.autoSkipIntro
    }

    /// Starts the intro (or recap) countdown on entering its range, and
    /// cancels it on leaving, when a playback hold begins, or when the
    /// viewer pauses or starts choosing a time.
    func autoSkipIntroIfNeeded(at time: Double) {
        guard !suppressHandoffProgress, autoSkipsActiveMarker,
              !isLoading,
              !hasReachedEndOfFile,
              !playbackHoldDefersAutomaticSkips,
              !viewerDefersAutomaticSkips,
              let introRange = activeIntroSkipRange,
              let key = currentIntroSkipKey(for: introRange) else {
            cancelPendingIntroAutoSkip()
            return
        }

        if let pendingAutoSkipIntroKey, pendingAutoSkipIntroKey != key {
            cancelPendingIntroAutoSkip()
        }

        guard time >= introRange.start, time < introRange.end else {
            if pendingAutoSkipIntroKey == key {
                cancelPendingIntroAutoSkip()
            }
            return
        }

        guard autoSkippedIntroKey != key,
              autoSkipIntroCancelledKey != key,
              pendingAutoSkipIntroKey != key else {
            return
        }

        beginIntroAutoSkipCountdown(key: key, range: introRange)
    }

    /// Shows 5, 4, 3, 2, 1 a second apart, then skips if the playhead is
    /// still in the range and nothing cancelled it. A lookup can correct the
    /// range during the count, so the skip goes to the end it has by then.
    private func beginIntroAutoSkipCountdown(key: String, range: TimeRange) {
        pendingAutoSkipIntroKey = key
        autoSkipIntroCountdownTask?.cancel()
        introAutoSkipCountdownSeconds = Self.introAutoSkipCountdownDefaultSeconds
        Self.logger.info(
            "[CMP-MARKERS] auto-skip intro countdown started target=\(range.end, privacy: .public)"
        )

        // A hold that begins and ends between two seconds of the count still
        // ends it: any hold since the count began moves this on.
        let holdGeneration = VividPlaybackHold.shared.generation
        autoSkipIntroCountdownTask = Task { @MainActor [weak self] in
            var remaining = Self.introAutoSkipCountdownDefaultSeconds
            while remaining > 0 {
                guard let self, !Task.isCancelled, self.pendingAutoSkipIntroKey != nil else { return }
                // A hold, a pause or a scrub that began during the count
                // ends it without a skip. The next time report in the range
                // starts it again once playback carries on.
                guard !self.playbackHoldDefersAutomaticSkips,
                      !self.viewerDefersAutomaticSkips,
                      VividPlaybackHold.shared.generation == holdGeneration else {
                    self.cancelPendingIntroAutoSkip()
                    return
                }
                self.introAutoSkipCountdownSeconds = remaining
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                remaining -= 1
            }

            // Whatever cancelled this count has already cleared it, and another
            // may be running by now.
            guard !Task.isCancelled else { return }
            guard let self,
                  !self.suppressHandoffProgress, self.autoSkipsActiveMarker,
                  !self.isLoading,
                  !self.hasReachedEndOfFile,
                  !self.playbackHoldDefersAutomaticSkips,
                  !self.viewerDefersAutomaticSkips,
                  VividPlaybackHold.shared.generation == holdGeneration,
                  let range = self.activeIntroSkipRange,
                  let key = self.currentIntroSkipKey(for: range),
                  self.pendingAutoSkipIntroKey == key,
                  self.autoSkipIntroCancelledKey != key,
                  self.autoSkippedIntroKey != key,
                  self.currentTime >= range.start,
                  self.currentTime < range.end else {
                self?.cancelPendingIntroAutoSkip()
                return
            }

            self.autoSkippedIntroKey = key
            self.pendingAutoSkipIntroKey = nil
            self.autoSkipIntroCountdownTask = nil
            self.introAutoSkipCountdownSeconds = nil
            Self.logger.info(
                "[CMP-MARKERS] auto-skip intro target=\(range.end, privacy: .public) current=\(self.currentTime, privacy: .public)"
            )
            self.withoutNotingViewer { self.seekTo(seconds: range.end, revealingControls: false) }
        }
    }

    func cancelPendingIntroAutoSkip() {
        autoSkipIntroCountdownTask?.cancel()
        autoSkipIntroCountdownTask = nil
        pendingAutoSkipIntroKey = nil
        introAutoSkipCountdownSeconds = nil
    }

    // MARK: - Automatic credits skip

    func autoSkipCreditsIfNeeded(at time: Double) {
        // Next Up opens over these credits and counts down to the next
        // episode, which is the skip.
        guard !suppressHandoffProgress, creditsNextUpRange == nil else { return }
        // Until the next episode is known, these may be such credits (a
        // resume inside them gets here first). This runs again on the next
        // time report.
        guard !isLoadingNextUpEpisode else { return }
        // Put off during a playback hold, a pause or a scrub, before the
        // marker is latched, so the first time report in the range once
        // playback carries on skips.
        guard !playbackHoldDefersAutomaticSkips, !viewerDefersAutomaticSkips else { return }
        let key = creditsRange.flatMap(currentCreditsSkipKey(for:))
        guard let target = CreditsAutoSkipPolicy.target(
            enabled: settings.autoSkipCredits,
            playbackEligible: !isLoading && !hasReachedEndOfFile,
            time: time,
            range: creditsRange,
            markerKey: key,
            lastSkippedKey: autoSkippedCreditsKey
        ), let key else {
            return
        }

        // Latch before seeking: a time report the seek causes straight away
        // must see this marker as handled.
        autoSkippedCreditsKey = key
        Self.logger.info(
            "[CMP-MARKERS] auto-skip credits target=\(target, privacy: .public) current=\(time, privacy: .public)"
        )
        withoutNotingViewer { performCreditsSkip(to: target) }
    }

    /// Skips to the end of the credits. Credits that run to the end of the
    /// file end the item through the normal end and Next Up path, because a
    /// seek to the exact duration would leave the engine paused on the last
    /// frame.
    func performCreditsSkip(to target: Double) {
        if duration.isFinite, duration > 0, target >= duration - 0.5 {
            currentTime = duration
            handleEndOfFile()
            return
        }
        seekTo(seconds: target, revealingControls: false)
    }

    // MARK: - Skip keys

    /// Identifies one intro or recap range in one session and file, so each
    /// is skipped automatically at most once.
    func currentIntroSkipKey(for range: TimeRange) -> String? {
        guard let sessionId = activePlaybackSessionId,
              let fileId = currentSelectedVersion?.fileId else {
            return nil
        }
        return "\(sessionId):\(fileId):\(range.start):\(range.end)"
    }

    func currentCreditsSkipKey(for range: TimeRange) -> String? {
        guard let sessionId = activePlaybackSessionId,
              let fileId = currentSelectedVersion?.fileId else {
            return nil
        }
        return "\(sessionId):\(fileId):credits:\(range.start):\(range.end)"
    }
}
