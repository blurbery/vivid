import Foundation

/// A title whose turn has come on a timetable, as Live's channels have.
struct ProgrammeEntry: Equatable, Sendable {
    /// Its place in the timetable, not the title, so the same title twice in
    /// a row is two entries.
    let slotID: String
    /// The movie or episode, as Next Up shows it.
    let episode: PlayerNextUpEpisode
    let isMovie: Bool
    /// The series' or movie's logo and background, already known.
    let artwork: PlayerNextUpTitleArtwork
    var posterURL: String?

    var contentId: String { episode.contentId }
}

/// Why a programme's title stopped.
enum ProgrammeFailure: Equatable, Sendable {
    /// The title itself can't play, so the next one still may.
    case title
    /// The server, the network or this device got in the way. Another title
    /// would only fail the same way.
    case service

    /// What an error from starting a title says about it.
    init(_ error: Error) {
        switch error {
        case let failure as PlaybackErrorInfo:
            self.init(failure)
        case let load as VividPlaybackController.LoadFailure:
            self.init(load.failure)
        case let refusal as PlaybackV3TerminalFailure:
            self = refusal.retryable ? .service : .title
        case HTTPError.http(let status, _), APIError.httpError(let status):
            self = [404, 410, 415, 422].contains(status) ? .title : .service
        case is VividLoadSpec.ValidationError, EmbyError.playbackUnavailable, JellyfinError.playbackUnavailable:
            self = .title
        default:
            self = .service
        }
    }

    private init(_ failure: PlaybackErrorInfo) {
        switch failure.kind {
        case .audioSessionUnavailable, .sourceRateLimited:
            self = .service
        case .sourceRefused where failure.underlyingDomain == nil:
            // The media address answered with this status.
            self = [401, 403, 429].contains(failure.underlyingCode) || failure.underlyingCode ?? 0 >= 500 ? .service : .title
        default:
            self = failure.transientSourceCode == nil ? .title : .service
        }
    }
}

/// Decides what a player plays by itself, in place of the queue, Shuffle and
/// the series order: Live, for the channel that's on. A player with one
/// leaves no trace (`PlayerViewModel.leavesNoTrace`).
@MainActor
protocol PlayerProgramme: AnyObject {
    /// The picture is in a page, with no controls over it. Titles then follow
    /// each other with no Next Up, and nothing skips by itself.
    var isPreview: Bool { get }
    /// What follows the title that's loaded.
    var following: ProgrammeEntry? { get }
    /// Where that starts, and how many seconds it has to wait for its time.
    /// Both are zero when the viewer asked for it, or isn't with the timetable.
    func startOfFollowing(automatically: Bool) -> (position: Double, wait: TimeInterval)
    /// Next Up moved on to `entry`.
    func playerMovedOn(to entry: ProgrammeEntry, at position: Double, automatically: Bool)
    /// The title's first picture.
    func playerShowedPicture()
    func playerReached(_ position: Double, of duration: Double)
    /// The title ended in the preview. The sleep timer may have been waiting
    /// for that, and then nothing follows.
    func playerReachedEnd(sleepTimerStopped: Bool)
    /// The title loaded, or the one that was to follow it, stopped for good.
    func playerFailed(_ failure: ProgrammeFailure, message: String)
    /// Returns once the last title's picture, about to be taken down for the
    /// next one, has something over it.
    func lastPictureIsCovered() async
}
