import Foundation
import OSLog

/// Cinema intros: the server's trailers and pre-rolls, played before a movie
/// that starts from its beginning (Settings > Playback > Cinema Intros, Emby
/// and Jellyfin).
///
/// Each intro is an ordinary load of its own item, marked by
/// `LoadRequest.cinemaIntro`, and the movie's own request waits in
/// `cinemaIntroQueue`. An intro is never reported: its session is only kept
/// alive and then stopped without a position, so it leaves no progress, no
/// watched state and nothing for a sync plugin, on its own item or the
/// movie's. An intro that ends, fails or is skipped moves on to the next
/// one, and the last one to the movie, so an intro can never keep the movie
/// from playing.
///
/// During a playback hold (a call, lost headphones) the chain still moves
/// on, but only the viewer's Skip starts what follows: an intro that ends or
/// fails by itself loads the next one, or the movie, paused.
extension PlayerViewModel {
    /// Where a movie's intros come from: the signed-in server. Tests replace
    /// it, so no server is asked.
    struct CinemaIntroSource: Sendable {
        var provider: @MainActor @Sendable () -> MediaServerProvider
        var plan: @Sendable (_ contentId: String, _ startFromBeginning: Bool, _ provider: MediaServerProvider) async -> CinemaIntroPlan?

        static let live = CinemaIntroSource(
            provider: { MediaServerProvider.active },
            plan: { contentId, startFromBeginning, provider in
                await CinemaIntroLookup.plan(contentId: contentId, startFromBeginning: startFromBeginning, provider: provider)
            }
        )
    }

    /// The intros before a movie and the movie's own start, kept while they
    /// play.
    struct CinemaIntroQueue {
        /// The movie's request, as the presenter asked for it.
        let feature: LoadRequest
        let featureResumePositionOverride: Double?
        let featureTitle: String?
        let intros: [CinemaIntro]
        /// A failure or automatic advance must not renew an interrupted start.
        var startGeneration: UInt64?
        /// The intro playing.
        var index = 0
    }

    /// What the player shows over an intro: what it is, where it sits in the
    /// run and what plays after them all.
    struct CinemaIntroPrompt: Equatable {
        let kind: CinemaIntro.Kind
        /// Counted from one.
        let position: Int
        let count: Int
        let featureTitle: String?

        /// Skip All only says something Skip doesn't while another intro
        /// follows this one.
        var offersSkipAll: Bool { position < count }

        var kindLabel: String {
            switch (kind, count > 1) {
            case (.trailer, true):
                String(localized: "Trailer \(position) of \(count)",
                       comment: "Cinema intro badge: which trailer of the intros before a movie, for example Trailer 1 of 2")
            case (.trailer, false):
                String(localized: "Trailer")
            case (.preRoll, true):
                String(localized: "Pre-roll \(position) of \(count)",
                       comment: "Cinema intro badge: which pre-roll video of the intros before a movie, for example Pre-roll 2 of 3")
            case (.preRoll, false):
                String(localized: "Pre-roll", comment: "Cinema intro badge: a short video the server plays before a movie")
            }
        }

        var upNextLabel: String? {
            featureTitle.map {
                String(localized: "Up next: \($0)", comment: "Cinema intro badge: the movie that plays after the intros")
            }
        }
    }

    /// True while the item loaded, or loading, is an intro.
    var isPlayingCinemaIntro: Bool { lastLoadRequest?.cinemaIntro != nil }

    var cinemaIntroPrompt: CinemaIntroPrompt? {
        guard let intro = lastLoadRequest?.cinemaIntro, let queue = cinemaIntroQueue else { return nil }
        return CinemaIntroPrompt(
            kind: intro.kind,
            position: queue.index + 1,
            count: queue.intros.count,
            featureTitle: queue.featureTitle
        )
    }

    /// Whether the Skip prompt shows. iPhone and iPad keep it up while an
    /// intro loads, so one that is slow to open can still be skipped; Apple
    /// TV mounts its controls once the intro has loaded.
    var showCinemaIntroSkip: Bool { cinemaIntroPrompt != nil && error == nil }

    // MARK: Starting

    /// Whether intros may be asked for now. Read again when the answer
    /// arrives, as a Prism session or an AirPlay route can start meanwhile.
    private func mayAskForCinemaIntros(request: LoadRequest, resumePositionOverride: Double?) -> Bool {
        #if os(iOS)
        let airPlayActive = Self.airPlayRouteID() != nil
        #else
        let airPlayActive = false
        #endif
        return CinemaIntroPolicy.mayAsk(
            enabled: settings.cinemaIntrosEnabled,
            provider: cinemaIntroSource.provider(),
            isDownload: request.offlineDownloadId != nil,
            // A Play from Beginning ignores any resume override. A Home card
            // showing progress still skips the lookup.
            resumePositionOverride: request.startFromBeginning ? nil : resumePositionOverride ?? request.cardPosition,
            isShuffle: shuffleQueue != nil,
            prismActive: PrismCenter.shared.coordinator != nil || PrismCenter.shared.phase != .idle,
            airPlayActive: airPlayActive
        )
    }

    /// Asks the server for the intros before `request`, for a player that
    /// has nothing loaded yet, and then starts them or the item itself.
    /// Returns false when this start has no intros to ask for, so the caller
    /// loads the item as usual.
    ///
    /// The first intro, or the item when there are none, starts with
    /// `startOrigin`: who asked for the item, as the caller would pass it to
    /// `beginFreshLoad`. Left out, it's the presentation's, as this only
    /// runs for a presentation's first load.
    func beginCinemaIntroLookup(
        for request: LoadRequest,
        resumePositionOverride: Double?,
        startOrigin: PlaybackStartOrigin? = nil
    ) -> Bool {
        guard !isDisposed, lastLoadRequest == nil, freshLoadTask == nil,
              mayAskForCinemaIntros(request: request, resumePositionOverride: resumePositionOverride) else {
            return false
        }
        let start = vividPlaybackController.pendingStart(startOrigin ?? presentationStartOrigin)
        let source = cinemaIntroSource
        let provider = source.provider()
        cinemaIntroLookupTask?.cancel()
        cinemaIntroLookupTask = Task { @MainActor [weak self] in
            let plan = await source.plan(request.contentId, request.startFromBeginning, provider)
            // A load that began meanwhile cancelled this one.
            guard let self, !Task.isCancelled, !self.isDisposed else { return }
            self.cinemaIntroLookupTask = nil
            self.startAfterCinemaIntroLookup(plan, request: request, resumePositionOverride: resumePositionOverride,
                                             startOrigin: self.vividPlaybackController.resolvedStart(start))
        }
        return true
    }

    private func startAfterCinemaIntroLookup(
        _ plan: CinemaIntroPlan?,
        request: LoadRequest,
        resumePositionOverride: Double?,
        startOrigin: PlaybackStartOrigin
    ) {
        guard let plan, let first = plan.intros.first,
              mayAskForCinemaIntros(request: request, resumePositionOverride: resumePositionOverride) else {
            beginFreshLoad(request: request, progressPosition: currentTime, resumePositionOverride: resumePositionOverride,
                           startOrigin: startOrigin)
            return
        }
        Self.logger.info("Playing \(plan.intros.count, privacy: .public) cinema intros before the movie")
        cinemaIntroQueue = CinemaIntroQueue(
            feature: request,
            featureResumePositionOverride: resumePositionOverride,
            featureTitle: plan.featureTitle,
            intros: plan.intros,
            startGeneration: startOrigin.holdGeneration ?? VividPlaybackHold.shared.generation
        )
        beginCinemaIntroLoad(first, progressPosition: nil, startOrigin: startOrigin)
    }

    private func beginCinemaIntroLoad(_ intro: CinemaIntro, progressPosition: Double?, startOrigin: PlaybackStartOrigin) {
        // A detail-page audio pick names a track of the movie's file, so it
        // waits for the movie.
        viewingAudioSeedOrdinal = nil
        // Time-limited like autoplay: an intro whose session never starts
        // gives way to the next one.
        beginFreshLoad(
            request: .cinemaIntro(intro),
            progressPosition: progressPosition,
            finalizeCurrentSession: true,
            origin: .autoplay,
            startOrigin: startOrigin
        )
    }

    // MARK: Moving on

    /// The viewer's Skip or Skip All. An explicit action, stamped here as it
    /// happens, so what follows plays through a playback hold and ends it.
    func skipCinemaIntro(all: Bool = false) {
        leaveCinemaIntro(all: all, startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp()))
    }

    /// Leaves the intro playing: for the next one, or for the movie after
    /// the last one or when `all` is set. The intro's session is stopped
    /// without a position. Called for a skip, a natural end and a failure
    /// alike. `startOrigin` is the viewer's Skip, or `.automatic` for an
    /// intro that ended, failed or gave way to AirPlay by itself: what
    /// follows then loads paused during a playback hold.
    func leaveCinemaIntro(all: Bool = false, startOrigin: PlaybackStartOrigin) {
        guard !isDisposed, isPlayingCinemaIntro, var queue = cinemaIntroQueue else { return }
        // The viewer's Skip ends a hold at the press, not when what follows
        // opens: if the next intro then can't be prepared, the film it gives
        // way to loads as automatic and would otherwise open paused.
        let hold = VividPlaybackHold.shared
        hold.acceptViewerStart(startOrigin)
        var nextOrigin = startOrigin
        if case .viewer(let stamp) = startOrigin {
            queue.startGeneration = stamp.holdGeneration
        } else if case .viewer(let stamp) = vividPlaybackController.playOrigin,
                  activeVividLoadEpoch != nil, hold.permitsPlay(.viewer(stamp)) {
            // Play during the intro renews the chain too.
            queue.startGeneration = stamp.holdGeneration
        } else if let generation = queue.startGeneration, generation != hold.generation {
            nextOrigin = .automaticLoad(holdGeneration: generation)
        }
        let position = completionProgressPositionForCurrentItem()
        // The intro's position is nothing the next item played. Left in
        // place, a Retry of a movie whose first load failed would start the
        // movie that far in.
        currentTime = 0
        duration = 0
        queue.index += 1
        if !all, queue.intros.indices.contains(queue.index) {
            cinemaIntroQueue = queue
            beginCinemaIntroLoad(queue.intros[queue.index], progressPosition: position, startOrigin: nextOrigin)
            return
        }
        // The movie starts as a new viewing, whatever was picked during an
        // intro, with the audio track picked on its detail page.
        viewingSubtitlePrefs = nil
        viewingAudioLanguage = nil
        viewingAudioSeedOrdinal = queue.feature.preferredAudioTrackIndex
        beginFreshLoad(
            request: queue.feature,
            progressPosition: position,
            finalizeCurrentSession: true,
            resumePositionOverride: queue.featureResumePositionOverride,
            startOrigin: nextOrigin
        )
    }

    /// An intro that can't play goes straight to the movie instead of ending
    /// at Retry. The intros after it are left out too: each could take its
    /// own time to fail, and Apple TV shows no Skip while one loads.
    /// Returns false when the item that failed isn't an intro.
    func skipFailedCinemaIntro(_ message: String) -> Bool {
        guard isPlayingCinemaIntro, cinemaIntroQueue != nil else { return false }
        Self.logger.warning("Cinema intro failed; playing the movie: \(MediaLogRedactor.sanitize(message), privacy: .public)")
        leaveCinemaIntro(all: true, startOrigin: .automatic)
        return true
    }
}

extension PlayerViewModel.LoadRequest {
    /// The load of one intro: its own item, from the start, with nothing
    /// carried over from the movie.
    static func cinemaIntro(_ intro: CinemaIntro) -> Self {
        var request = Self(
            contentId: intro.contentId,
            preferredFileId: nil,
            preferredAudioTrackIndex: nil,
            preferredSubtitleTrackIndex: nil,
            preferredSidecarSubtitleTrackId: nil,
            startFromBeginning: true
        )
        request.cinemaIntro = intro
        return request
    }
}
