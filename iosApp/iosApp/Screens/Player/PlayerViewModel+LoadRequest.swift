import Foundation

extension PlayerViewModel {
    /// What a load asks for: the item, the file, the track picks and how to
    /// start. Kept as `lastLoadRequest`, so renewals, retries, seek reloads
    /// and quality changes repeat it.
    struct LoadRequest {
        let contentId: String
        let preferredFileId: Int?
        var preferredAudioTrackIndex: Int?
        var preferredSubtitleTrackIndex: Int?
        var preferredSidecarSubtitleTrackId: Int64?
        /// Emby and Jellyfin: the file the track picks above were read from,
        /// once one has been opened. Kept apart from `preferredFileId`, which
        /// a quality change leaves nil so the quality can pick another file.
        /// Nil means the picks belong to `preferredFileId`.
        var trackSourceFileId: Int? = nil
        var startFromBeginning: Bool
        /// A streamed episode of a shuffle, which plays from its beginning on
        /// any cut. A page also asks for the beginning, but only of its own.
        var isShuffled = false
        /// The Silo combined index of the subtitle. Unlike
        /// `preferredSubtitleTrackIndex`, it can also name external,
        /// downloaded and server-extracted subtitle rows.
        var preferredProtocolV3SubtitleIndex: Int? = nil
        /// Set for local playback of a completed download. The load is
        /// prepared by `OfflinePlaybackBuilder` instead of a server session,
        /// so a retry after an error stays offline.
        var offlineDownloadId: String? = nil
        /// Set on a start from Home or a play link, whose downloaded copy may
        /// take over if the server never answers. Recovery copies drop it:
        /// by then the server has answered.
        var downloadStandIn: DownloadStandIn? = nil
        /// An explicit quality for this load (a quality change in the
        /// player); wins over `PlayerSettings.preferredQuality` in the bridge.
        var preferredQualityOverride: String? = nil
        /// Set when `preferredQualityOverride` carries the current playback's
        /// quality forward rather than a new choice in the player: the load
        /// repeats this cap instead of working one out from the override.
        /// Nil means the override is a new choice (or there is none).
        var carriedBandwidthCap: CarriedBandwidthCap? = nil
        /// Decided by `beginFreshLoad` as a title starts, and kept by every
        /// later load of it.
        var startQuality = StartQuality()
        /// Continue Watching only: pick the server's last-used file before
        /// applying the profile's automatic quality preference.
        var prefersLastUsedVersion = false
        var movieLimit: MoviePlaybackLimit? = nil
        /// The cut to play, for a title with more than one: the one a page or
        /// a queue entry named, then the one that opened. A quality change or
        /// a reload picks its file inside it.
        var edition: String? = nil
        /// A download's: the cut its page knew the resume position to be of.
        /// Nil leaves the player to tell from the position alone.
        var resumeEdition: String? = nil
        /// The position on the Home card this start came from. Kept apart
        /// from an explicit resume position, so repeating the request keeps
        /// it a fallback for an item fetched without progress. Cleared once
        /// the item plays.
        var cardPosition: Double? = nil
        /// A reload of the same item whose subtitle indexes carry what Auto
        /// chose, so it stays on screen. The choice stays Auto's: switching
        /// audio afterwards still runs Auto again.
        var keepsAutomaticSubtitles = false
        /// Set when this load plays one of the server's cinema intros before
        /// a movie, not the title itself. Reloads of the intro keep it.
        var cinemaIntro: CinemaIntro? = nil
        /// Set by Retry when the audio index is the track that was playing,
        /// read back from the same file, rather than a pick from a detail
        /// page. An older download's saved details can't confirm it, so it's
        /// kept for the engine to check once it opens the file.
        var audioRestoredFromPlayback = false
        /// How the viewer asked the item to start, for a Retry before it has
        /// played. `beginFreshLoad` fills it in, and recovery copies carry it
        /// without starting from it themselves.
        var startIntent: StartIntent? = nil

        struct StartIntent: Equatable {
            var startFromBeginning = false
            /// Nil leaves it to the place saved on the server or with the
            /// download.
            var resumePosition: Double? = nil
            /// Whether `resumePosition` counts even right at the item's end.
            var allowsNearEndResume = false
            /// The viewer's own Resume, which starts a little early.
            var stepsBack = false
        }

        /// The same request, resuming at the reload's own position. A Play
        /// from Beginning ignores any resume override, so a retry or seek
        /// reload of an item that has already played mustn't repeat it.
        func resumingInPlace() -> LoadRequest {
            var request = self
            request.startFromBeginning = false
            request.startIntent = nil
            return request
        }

        /// A request for the same item with new file and track picks, keeping
        /// the viewer's quality choice for this playback. Recovery mustn't
        /// fall back to the saved preference just because the tracks or file
        /// changed.
        func copyForRecovery(
            preferredFileId: Int?,
            preferredAudioTrackIndex: Int?,
            preferredSubtitleTrackIndex: Int?,
            preferredSidecarSubtitleTrackId: Int64?,
            offlineDownloadId: String?,
            serverSubtitlesDisabled: Bool = false
        ) -> LoadRequest {
            var request = LoadRequest(
                contentId: contentId,
                preferredFileId: preferredFileId,
                preferredAudioTrackIndex: preferredAudioTrackIndex,
                preferredSubtitleTrackIndex: preferredSubtitleTrackIndex,
                preferredSidecarSubtitleTrackId: preferredSidecarSubtitleTrackId,
                startFromBeginning: false,
                offlineDownloadId: offlineDownloadId,
                preferredQualityOverride: preferredQualityOverride,
                carriedBandwidthCap: carriedBandwidthCap
            )
            request.startQuality = startQuality
            request.startIntent = startIntent
            request.isShuffled = isShuffled
            request.trackSourceFileId = trackSourceFileId
            // A sidecar picked after the last Silo plan asks the new session
            // for its combined index; keeping the old plan's index would pick
            // its embedded subtitle again. Local Off also goes with a burn-in,
            // so only an explicit server Off clears the server's index.
            if serverSubtitlesDisabled {
                request.preferredProtocolV3SubtitleIndex = nil
            } else if let preferredSidecarSubtitleTrackId,
                      SubtitleTrackIdSpace.isSidecar(preferredSidecarSubtitleTrackId) {
                request.preferredProtocolV3SubtitleIndex = SubtitleTrackIdSpace.sidecarIndex(
                    from: preferredSidecarSubtitleTrackId
                )
            } else {
                request.preferredProtocolV3SubtitleIndex = preferredProtocolV3SubtitleIndex
            }
            request.prefersLastUsedVersion = prefersLastUsedVersion
            request.movieLimit = movieLimit
            request.edition = edition
            request.resumeEdition = resumeEdition
            request.cardPosition = cardPosition
            request.cinemaIntro = cinemaIntro
            return request
        }

        /// The request a renewal sends, taken from an adopted Silo plan. The
        /// player's track lists are short-lived and can already be empty when
        /// a failed source reports that its session has gone.
        func adoptingProtocolV3Intent(
            plan: PlaybackV3Plan,
            selectedVersion: FileVersion,
            activeQualityId: String,
            bandwidthCap: CarriedBandwidthCap = .savedSetting
        ) -> LoadRequest {
            // Same resolution order as `PlaybackV3Plan.selectedSubtitleInventoryItem`.
            // An `off` plan selects nothing, even if it still carries an old
            // identity.
            let isSubtitleOff = plan.subtitle.mode == PlaybackProtocolV3.SubtitleMode.off
            let selectedSubtitleIndex = isSubtitleOff ? nil : plan.selectedSubtitleCombinedIndex
            let selectedSubtitle = isSubtitleOff ? nil : plan.selectedSubtitleInventoryItem
            let embeddedFFmpegIndex: Int? = selectedSubtitle.flatMap { item in
                // A sidecar is the server's chosen file even when it was
                // extracted from an embedded stream. Arming both identities
                // would publish and select the same subtitle twice.
                if let embedded = plan.subtitle.embedded { return embedded.streamIndex }
                guard item.source == "embedded", item.delivery != "sidecar" else { return nil }
                return ApplePlaybackV3PlanAdapter.ffmpegSubtitleStreamIndex(
                    serverCombinedIndex: item.combinedIndex,
                    in: selectedVersion,
                    inventory: plan.subtitle.inventory
                )
            }
            let sidecarTrackId: Int64? = selectedSubtitle.flatMap { item in
                guard plan.subtitle.embedded == nil, item.delivery == "sidecar" else { return nil }
                return SubtitleTrackIdSpace.makeSidecarTrackId(urlIndex: item.combinedIndex)
            }
            var request = copyForRecovery(
                preferredFileId: plan.effectiveMediaFileId,
                preferredAudioTrackIndex: plan.selectedTracks.audio?.index,
                preferredSubtitleTrackIndex: embeddedFFmpegIndex,
                preferredSidecarSubtitleTrackId: sidecarTrackId,
                offlineDownloadId: offlineDownloadId
            )
            request.preferredProtocolV3SubtitleIndex = selectedSubtitleIndex
            request.preferredQualityOverride = activeQualityId
            // A renewal repeats this plan's quality, so it keeps the plan's cap.
            request.carriedBandwidthCap = bandwidthCap
            return request
        }
    }

    /// What started a `beginFreshLoad`. It decides whether starting the
    /// session has a time limit and how a failure is shown.
    enum LoadOrigin {
        /// The viewer picked an item: no time limit, Retry on failure.
        case userInitiated
        /// Autoplay from the Next Up postroll: time-limited, and a failure
        /// goes back to the postroll with `nextUpStartError`.
        case autoplay
        /// Automatic recovery: time-limited like autoplay (only a viewer's
        /// own pick has no limit). A failure ends at Retry, which resumes in
        /// place.
        case recovery
        /// A committed receiver lost to a reset. A recovery in every other
        /// way: its time limit, play intent and Retry on failure.
        case resetReceiver
    }

    enum BeginFreshLoadError: Error {
        case startSessionTimeout
    }
}
