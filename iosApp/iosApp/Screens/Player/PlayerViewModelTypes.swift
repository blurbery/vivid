import Foundation

/// Chapters read from the media by Lucid Engine.
struct PlayerChapterInfo: Equatable, Identifiable, Sendable {
    let index: Int
    let title: String?
    let time: Double
    var id: Int { index }
}

/// Whether the credits setting should skip now.
///
/// Kept outside the player so every edge can be tested: the view model owns
/// the seek, and this decides whether the current time is the first eligible
/// visit to this session, file and marker.
enum CreditsAutoSkipPolicy {
    static func target(
        enabled: Bool,
        playbackEligible: Bool,
        time: Double,
        range: TimeRange?,
        markerKey: String?,
        lastSkippedKey: String?
    ) -> Double? {
        guard enabled,
              playbackEligible,
              time.isFinite,
              let range,
              range.start.isFinite,
              range.end.isFinite,
              range.start >= 0,
              range.end > range.start,
              let markerKey,
              markerKey != lastSkippedKey,
              time >= range.start,
              time < range.end else {
            return nil
        }
        return range.end
    }
}

/// Whether an episode's credits hand over to Next Up instead of offering
/// Skip Credits.
///
/// Only credits that run to the end of the file qualify: a marker that stops
/// earlier has a scene after it, which Skip Credits jumps to. A marker that
/// starts in the first half of the file is taken to be wrong.
enum CreditsNextUpPolicy {
    /// Credits ending this close to the end of the file run to the end.
    static let endToleranceSeconds: Double = 10

    static func range(credits: TimeRange?, duration: Double, hasNextEpisode: Bool) -> TimeRange? {
        guard hasNextEpisode,
              let credits,
              duration.isFinite, duration > 0,
              credits.start.isFinite, credits.end.isFinite,
              credits.end > credits.start,
              credits.end >= duration - endToleranceSeconds,
              CreditsPlausibility.isPlausible(credits, duration: duration) else {
            return nil
        }
        return credits
    }
}

/// An episode with no file, or offline one that isn't downloaded, that Next Up
/// passed over to reach the one it offers.
struct PlayerNextUpMissingEpisode: Hashable {
    let seasonNumber: Int
    let episodeNumber: Int
    /// Not the season being played, so its number alone would be ambiguous.
    let isInAnotherSeason: Bool
    /// Passed over offline, where the server may well have it. Always in the
    /// season being played.
    var isNotDownloaded = false

    var message: String {
        if isNotDownloaded {
            return String(localized: "Episode \(String(episodeNumber)) isn't downloaded",
                          comment: "Next Up offline: an episode of the season being played isn't on this device and was skipped")
        }
        if isInAnotherSeason {
            return String(localized: "Season \(String(seasonNumber)), Episode \(String(episodeNumber)) isn't available",
                          comment: "Next Up: an episode in another season has no file on the server and was skipped")
        }
        return String(localized: "Episode \(String(episodeNumber)) isn't available",
                      comment: "Next Up: an episode of the season being played has no file on the server and was skipped")
    }
}

/// The episode Next Up offers after the current one.
struct PlayerNextUpEpisode: Identifiable, Hashable {
    let contentId: String
    let seriesId: String?
    let seriesTitle: String?
    let seasonNumber: Int
    let episodeNumber: Int
    let title: String
    let overview: String?
    let runtime: Int?
    let stillUrl: String?
    let stillThumbhash: String?
    let airDate: String?
    /// The download that plays it, when the current episode plays offline.
    let offlineDownloadId: String?
    /// The first missing episode between the current one and this one. With
    /// one, Next Up says so and only the viewer's Play Now plays on.
    let missingEpisode: PlayerNextUpMissingEpisode?

    var id: String { contentId }
    var episodeLabel: String {
        String(localized: "S\(String(seasonNumber)):E\(String(episodeNumber))", comment: "Season and episode number, for example S1:E3")
    }

    init(contentId: String, seriesId: String?, seriesTitle: String?, seasonNumber: Int, episodeNumber: Int,
         title: String, overview: String?, runtime: Int?, stillUrl: String?, stillThumbhash: String?,
         airDate: String?, offlineDownloadId: String?, missingEpisode: PlayerNextUpMissingEpisode? = nil) {
        self.contentId = contentId
        self.seriesId = seriesId
        self.seriesTitle = seriesTitle
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.overview = overview
        self.runtime = runtime
        self.stillUrl = stillUrl
        self.stillThumbhash = stillThumbhash
        self.airDate = airDate
        self.offlineDownloadId = offlineDownloadId
        self.missingEpisode = missingEpisode
    }

    init(episode: EpisodeListItem, seriesId: String?, seriesTitle: String?,
         missingEpisode: PlayerNextUpMissingEpisode? = nil) {
        contentId = episode.contentId
        self.seriesId = seriesId
        self.seriesTitle = seriesTitle
        seasonNumber = episode.seasonNumber
        episodeNumber = episode.episodeNumber
        let trimmedTitle = episode.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedTitle, !trimmedTitle.isEmpty {
            title = trimmedTitle
        } else {
            title = String(localized: "Episode \(String(episode.episodeNumber))", comment: "Fallback title for an untitled episode")
        }
        overview = episode.overview
        runtime = episode.runtime
        stillUrl = episode.stillUrl
        stillThumbhash = episode.stillThumbhash
        airDate = episode.airDate
        offlineDownloadId = nil
        self.missingEpisode = missingEpisode
    }
}

/// The requests Next Up makes for the episode after the one streaming.
struct PlayerNextUpRequests {
    var seasons: @MainActor (_ seriesId: String) async throws -> [Season] = {
        try await VividAPI.shared.seasons(seriesId: $0).seasons
    }
    var episodes: @MainActor (_ seriesId: String, _ seasonNumber: Int) async throws -> [EpisodeListItem] = {
        try await VividAPI.shared.episodes(seriesId: $0, seasonNumber: $1).episodes
    }
    /// The server's own list of missing episodes, when it keeps one.
    var missingList: @MainActor () async -> SiloMissingEpisodes.SeasonList? = {
        await SiloMissingEpisodes.shared.seasonList()
    }
}

/// The logo and background of the series or movie being played, shown on
/// Next Up.
struct PlayerNextUpTitleArtwork: Hashable {
    /// The series for an episode, otherwise the movie itself.
    let titleId: String
    let title: String
    let logoUrl: String?
    let backdropUrl: String?
    let backdropThumbhash: String?
}

/// An item in the player's On Deck row.
struct PlayerOnDeckItem: Identifiable, Hashable {
    let sectionItem: SectionItem
    let contentId: String
    let title: String
    let seriesTitle: String?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let positionSeconds: Double?
    let durationSeconds: Double?
    let artworkUrl: String?
    let artworkThumbhash: String?

    var id: String { contentId }

    var primaryTitle: String {
        if let seriesTitle, !seriesTitle.isEmpty {
            return seriesTitle
        }
        return title
    }

    init(
        item: SectionItem,
        artworkUrl preferredArtworkUrl: String? = nil,
        artworkThumbhash preferredArtworkThumbhash: String? = nil
    ) {
        sectionItem = item
        contentId = item.contentId
        title = item.title
        seriesTitle = item.seriesTitle
        seasonNumber = item.seasonNumber
        episodeNumber = item.episodeNumber
        positionSeconds = item.positionSeconds
        durationSeconds = item.durationSeconds
        artworkUrl = preferredArtworkUrl ?? item.backdropUrl
        artworkThumbhash = preferredArtworkThumbhash ?? item.backdropThumbhash
    }
}

/// What the player's controls may offer for the active load.
struct PlayerBackendCapabilities: Equatable {
    let supportsBufferedAhead: Bool
    let supportsSecondarySubtitles: Bool
    let supportsChapters: Bool
    let supportsVideoGravity: Bool
    let supportsSubtitleDelay: Bool
    let supportsSubtitleStyling: Bool

    static func vivid(
        subtitleOverlayControls: Bool,
        hasTextSubtitleTrack: Bool
    ) -> PlayerBackendCapabilities {
        PlayerBackendCapabilities(
            supportsBufferedAhead: true,
            supportsSecondarySubtitles: hasTextSubtitleTrack,
            supportsChapters: true,
            supportsVideoGravity: true,
            supportsSubtitleDelay: true,
            supportsSubtitleStyling: subtitleOverlayControls
        )
    }
}

/// Ends video playback at an app identity boundary: sign-out, a server or
/// profile switch, or a cleared session.
///
/// Those transitions replace the signed-in view tree, which removes the
/// player cover, and that path deliberately defers the player's `cleanup()`
/// while Picture in Picture is engaged. Nothing else ends an engaged video
/// session, so without this the previous identity's engine, its open server
/// session and a live PiP window would all carry on into the next identity.
///
/// Callable from the shared sign-in paths on every platform; it does nothing
/// where video Picture in Picture isn't hosted.
enum PlayerIdentityBoundary {
    static func endEngagedVideoPictureInPicture() {
        #if os(iOS)
        PictureInPictureCoordinator.endEngagedSessionForIdentityChange()
        #endif
    }

    /// The same for a profile switch that can wait before it changes the
    /// sign-in: the video's last position and Stop go out first. A server
    /// that doesn't answer holds the switch for `limit` at most.
    @MainActor
    static func endPictureInPictureAfterLastReport(limit: Duration = .seconds(2)) async {
        #if os(iOS)
        let coordinator = PictureInPictureCoordinator.shared
        let player = coordinator.engagedOwner as? PlayerViewModel
        coordinator.endSessionForIdentityChange()
        // One still on screen ends when its cover goes, not here.
        guard let player, player.isDisposed else { return }
        await player.waitForCleanupCompletion(upTo: limit)
        #endif
    }
}

#if DEBUG
/// What the player asked the server, the engine and the offline store to do,
/// recorded for XCTest. Only a test installs one. While it's installed,
/// offline progress is recorded here instead of being written to the
/// download store, so tests never touch saved downloads.
@MainActor
final class PlayerTestRecorder {
    enum Entry: Equatable {
        /// An early end asked to reopen the same route. Whether the reopen
        /// started shows in what follows it.
        case sameRouteReopenRequest
        /// A reload that couldn't resume in place asked Silo to re-anchor
        /// the route at this source position instead.
        case recoveryReanchor(position: Double)
        /// An Emby, Jellyfin or other URL stream about to be opened again at
        /// this position, once the device has a network path.
        case directStreamReopen(position: Double)
        /// The source about to be opened again on a new engine at this
        /// position, after a media services reset.
        case mediaServicesRebuild(position: Double)
        /// A replan about to be sent, with the audio ordinal it asks for.
        case serverReplan(classification: String, audioTrackIndex: Int?)
        case terminalError(String)
        /// Silo ended the session for good, with this reason code, and the
        /// player left it.
        case serverEndedSession(String)
        case postroll(videoEnded: Bool)
        case watchedMutation(contentId: String)
        case progressReport(position: Double, completedContentId: String?)
        case offlineProgress(position: Double, completed: Bool)
    }

    /// Supply a local file in place of the server's async session start.
    var prepareFreshPlayback: (@MainActor (Double?) async throws -> PreparedPlayback)?
    private(set) var entries: [Entry] = []
    var freshResumePosition: Double?
    var freshStepsBack = false
    var replanPosition: Double?
    /// A local session in place of the server's fresh start or replan and commit.
    var resetPlayback: PreparedPlayback?
    var resetReplanError: HTTPError?
    /// Silo's answer to any other replan, once the test is ready to give it.
    var replanAnswer: (@MainActor () async throws -> PreparedPlayback)?
    var syncRenewalProgress: (@MainActor () async -> Void)?
    var promoteResetCandidate = false
    var beforeRecoveryReadinessCheck: (@MainActor () async -> Void)?
    var afterReplanBridgeCommit: (@MainActor () -> Void)?
    /// The starts Next Up asked to have prepared for the next episode. With
    /// a recorder installed they're kept here and never sent to the server.
    private(set) var preparedNextStarts: [PlaybackSessionBridge.StartRequest] = []

    func record(_ entry: Entry) {
        entries.append(entry)
    }

    func recordPreparedNextStart(_ request: PlaybackSessionBridge.StartRequest) {
        preparedNextStarts.append(request)
    }
}
#endif

/// Marker ranges containing the playhead. Ranges are start-inclusive and
/// end-exclusive, matching the skip buttons and auto-skip checks.
struct PlayerSkipWindow: Equatable {
    var inRecap = false
    var inIntro = false
    var inCredits = false

    init() {}

    init(time: Double, recap: TimeRange?, intro: TimeRange?, credits: TimeRange?) {
        func contains(_ range: TimeRange?) -> Bool {
            guard let range else { return false }
            return time >= range.start && time < range.end
        }
        inRecap = contains(recap)
        inIntro = contains(intro)
        inCredits = contains(credits)
    }
}
