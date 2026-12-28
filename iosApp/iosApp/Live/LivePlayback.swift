import Foundation
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Live's one player: which title is on, whether it's in the preview or at
/// full screen, and what follows. From the moment a title starts it's an
/// ordinary playback. You can pause, rewind and fast forward, and nothing
/// pulls you back to the timetable.
///
/// The player is made for the first title and kept until Live stops, so the
/// preview and full screen are two sizes of one picture and going between
/// them loads nothing. `LivePlayerHost` shows it.
@MainActor
@Observable
final class LivePlayback {
    static let shared = LivePlayback()

    enum Phase: Equatable {
        /// The preview is black and empty.
        case idle
        case preview
        /// Growing to full screen.
        case expanding
        case fullScreen
        /// Shrinking back to the preview.
        case returning
    }

    private(set) var phase: Phase = .idle
    /// The title that's playing, with the times it had in the timetable.
    private(set) var programme: LiveProgramme?
    /// False until this title's first picture, so its artwork can stand in.
    private(set) var hasPicture = false
    /// Still with the timetable, so its times describe what's playing and the
    /// channel's next title starts at its time. Pausing, rewinding, skipping
    /// ahead or starting over leaves it. A channel that ran ahead by itself,
    /// as titles ended before their time, hasn't left it: there's nothing for
    /// Back to Live to go back to.
    private(set) var isWithTimetable = true
    /// Whole minutes left, rounded up. Changes once a minute.
    private(set) var minutesLeft = 0
    /// Why the preview went empty by itself. Cleared as the next title starts.
    private(set) var failure: String?

    /// The player behind the preview and full screen. Nil while idle.
    private(set) var player: PlayerViewModel?
    /// Where the picture is, or is on its way to: the whole screen, or its
    /// place on the page. Changes with the animation that moves it.
    private(set) var fillsScreen = false
    #if os(iOS)
    /// The side of an iPhone the picture turns to on its own way to full
    /// screen, while the screen and the page stay upright. The screen itself
    /// turns, unseen, once the picture covers it, and stands up again before
    /// the picture goes back. Nil when nothing turns.
    private(set) var turnsTo: UIInterfaceOrientationMask?
    /// The screen as the picture was last laid out in it.
    @ObservationIgnored var screen = CGSize.zero
    #endif
    /// The title's artwork stands in for its picture. Set by a press or by
    /// the title before ending in the preview; Next Up at full screen has a
    /// look of its own.
    private(set) var artworkStandsIn = false
    /// The title followed the last one by itself, so its artwork fades in
    /// over that one's last frame instead of over black.
    private(set) var followsOn = false

    /// The player has its first picture and isn't playing it. A title that has
    /// just played out isn't paused: the next one is on its way. The time is
    /// only read while nothing plays, so a page isn't redrawn with it.
    var isPaused: Bool {
        guard hasPicture, let player, !player.isPlaying else { return false }
        return !(player.duration > 0 && player.duration - player.currentTime < 2)
    }
    var channelID: String? { programme?.channelID }
    var isFullScreen: Bool { phase == .expanding || phase == .fullScreen || phase == .returning }

    // MARK: The timetable

    /// What Live's player asks of the store. Tests give it their own.
    struct Timetable {
        var channels: @MainActor () -> [String]
        var current: @MainActor (_ channelID: String) -> LiveProgramme?
        var after: @MainActor (LiveProgramme) -> LiveProgramme?
        var couldNotPlay: @MainActor (LiveProgramme) -> Void

        @MainActor static let store = Timetable(
            channels: { LiveStore.shared.channels.map(\.id) },
            current: { LiveStore.shared.programme($0) },
            after: { LiveStore.shared.programme(after: $0) },
            couldNotPlay: { LiveStore.shared.couldNotPlay($0) }
        )
    }

    /// How far the viewer may move from the timetable and still be with it.
    static let timetableTolerance: TimeInterval = 45
    /// Load times and lengths a little off put a channel left playing a few
    /// seconds out with each title. This much is let go, so titles mostly
    /// start at their first second. More than this and the next one starts
    /// where the timetable is, so it never adds up.
    static let timetableSlack: TimeInterval = 10
    /// The most of a title's beginning that's passed over to catch up, or the
    /// longest it waits for its time. A title listed far from its real length
    /// mustn't cost the next one its opening or leave the picture standing:
    /// that one starts at its beginning, off the timetable.
    static let mostPassedOver: TimeInterval = 120
    static let longestWait: TimeInterval = 45
    /// How long the next title's artwork takes to fade in over the last
    /// picture of the one before.
    static let followingFade: TimeInterval = 0.5
    /// How many titles in a row may fail before Live gives up on the channel.
    static let failuresBeforeStopping = 3

    @ObservationIgnored private let timetable: Timetable
    @ObservationIgnored private let makePlayer: @MainActor () -> PlayerViewModel
    /// Goes up with every start and stop, so work left over from an earlier
    /// title finds itself out of date.
    @ObservationIgnored private var starts = 0
    /// The same for the picture's moves.
    @ObservationIgnored private var moves = 0
    @ObservationIgnored private var failuresInARow = 0
    /// How far behind the timetable the title began, or ahead of it when
    /// negative. The viewer's own moves are measured from here.
    @ObservationIgnored private var beganBehind: TimeInterval = 0
    /// The start of the first title in an unbroken run of one following
    /// another.
    @ObservationIgnored private var runBegan: Date?
    /// When that fade is over. The picture under it stays up until then.
    @ObservationIgnored private var covered: ContinuousClock.Instant?
    /// A title that ended early leaves the next one waiting for its time.
    @ObservationIgnored private var waitingToStart: (@MainActor () -> Void)?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var leftOnScreen: LeftOnScreen?
    /// Tests replace it.
    @ObservationIgnored var asksWhoIsWatching: @MainActor () -> Bool = { TVSavedAccountStore.shared.showsSelector }

    init(timetable: Timetable? = nil, makePlayer: (@MainActor () -> PlayerViewModel)? = nil) {
        self.timetable = timetable ?? .store
        self.makePlayer = makePlayer ?? { LivePlayback.newPlayer() }
    }

    private static func newPlayer() -> PlayerViewModel {
        #if DEBUG
        return LiveFixturePlayer.make()
        #else
        return PlayerViewModel()
        #endif
    }

    // MARK: Choosing what plays

    /// What a channel is showing this viewer now. Mostly the timetable's
    /// title. But a file can be minutes shorter than it's listed, and then
    /// the channel has moved on while the timetable still has the title that
    /// ended here. That one is over, and what followed it is what's on.
    private func onNow(_ id: String, playing: LiveProgramme?, runBegan: Date?) -> LiveProgramme? {
        guard let listed = timetable.current(id) else { return nil }
        guard let playing, let runBegan, playing.channelID == id,
              listed.start >= runBegan, listed.start < playing.start else { return listed }
        return playing
    }

    private func onNow(_ id: String) -> LiveProgramme? { onNow(id, playing: programme, runBegan: runBegan) }

    /// A press on a channel or its current title. The first plays it in the
    /// preview at the timetable's point, the second opens it full screen. One
    /// that's playing a few seconds either side of the timetable is still
    /// that channel, so the press doesn't start it again.
    func press(channel id: String) {
        guard let current = onNow(id) else { return }
        let isOn = programme?.id == current.id || (channelID == id && isWithTimetable)
        if isOn { expand() } else { begin(current, at: .timetable) }
    }

    /// A later title from the guide, from its beginning.
    func play(_ programme: LiveProgramme) {
        if self.programme?.id == programme.id { expand() } else { begin(programme, at: .position(0)) }
    }

    /// The title that's on, or the one playing if it's this channel's, from
    /// its beginning.
    func startOver(channel id: String) {
        let own = programme?.channelID == id ? programme : onNow(id)
        if let own { begin(own, at: .position(0)) }
    }

    /// Rejoins the channel where the timetable is.
    func backToLive(channel id: String) {
        if let current = onNow(id) { begin(current, at: .timetable) }
    }

    func togglePause() {
        guard waitingToStart == nil else { return }
        player?.togglePlayPause()
    }

    /// Stops playback and empties the preview.
    func stop() { stop(saying: nil) }

    private func stop(saying message: String?) {
        starts += 1
        moves += 1
        clock?.cancel()
        clock = nil
        leftOnScreen = nil
        waitingToStart = nil
        failuresInARow = 0
        failure = message
        phase = .idle
        fillsScreen = false
        #if os(iOS)
        turnsTo = nil
        #endif
        programme = nil
        hasPicture = false
        artworkStandsIn = false
        isWithTimetable = true
        minutesLeft = 0
        guard let player else { return }
        self.player = nil
        let finished = player.completedContentIdsNeedingDetailAdvance
        let changed = player.contentIdsNeedingDetailRefresh
        player.cleanup()
        #if os(tvOS)
        // Only a title that was really watched changes a page.
        guard !finished.isEmpty else { return }
        Task {
            await player.waitForCleanupCompletion()
            await PlayerView.refreshScreensAfterPlayback(played: changed, finished: finished)
        }
        #endif
    }

    private enum StartPoint { case timetable, position(Double) }

    /// Where the title after one that ended starts to be with the timetable,
    /// and how long it has to wait to be.
    private func timetablePoint(of programme: LiveProgramme) -> (position: Double, wait: TimeInterval) {
        let behind = Date.now.timeIntervalSince(programme.start)
        if behind > Self.timetableSlack { return (behind <= Self.mostPassedOver ? min(behind, programme.seconds) : 0, 0) }
        return (0, behind < -Self.timetableSlack && behind >= -Self.longestWait ? -behind : 0)
    }

    /// Every title starts here, in the one player. `followingOn` keeps the
    /// viewer's picks from the title before. `run` is when the run of titles
    /// it carries on began, nil for a title that starts one.
    private func begin(_ next: LiveProgramme, at point: StartPoint, followingOn: Bool = false,
                       run: Date? = nil, startOrigin: PlaybackStartOrigin? = nil) {
        starts += 1
        let start = starts
        if !followingOn, next.id != programme?.id { runBegan = run ?? next.start }
        leftOnScreen = nil
        waitingToStart = nil
        failure = nil
        programme = next
        hasPicture = false
        followsOn = followingOn
        artworkStandsIn = true
        let fades = followingOn && next.title.backdropURL != nil && !UIAccessibility.isReduceMotionEnabled
        covered = fades ? .now + .seconds(Self.followingFade) : nil
        if phase == .idle { phase = .preview }
        var position: Double
        var wait: TimeInterval = 0
        var isWith = true
        switch point {
        case .timetable where followingOn:
            (position, wait) = timetablePoint(of: next)
        case .timetable:
            // A press joins the title where it is, to the second.
            position = min(max(0, Date.now.timeIntervalSince(next.start)), next.seconds)
        case .position(let seconds):
            position = seconds
            isWith = false
        }
        if position < 1 { position = 0 }
        settleClock(startingAt: position, after: wait, isWithTimetable: isWith)
        describe(position: position, duration: next.seconds)
        let origin = startOrigin ?? .viewer(VividPlaybackHold.shared.viewerStamp())
        let load: @MainActor () -> Void = { [weak self] in
            guard let self, self.starts == start else { return }
            self.waitingToStart = nil
            self.currentPlayer().playProgramme(ProgrammeEntry(next), at: position, followingOn: followingOn,
                                               startOrigin: origin)
        }
        watchClock()
        guard wait > 0 else { return load() }
        waitingToStart = load
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            // Opening it full screen may have started it already.
            guard let self, self.starts == start else { return }
            self.waitingToStart?()
        }
    }

    private func currentPlayer() -> PlayerViewModel {
        if let player, !player.isDisposed { return player }
        let made = makePlayer()
        made.programme = self
        // The preview never changes the TV's mode.
        made.vividEngine.setDisplayMatching(phase == .fullScreen ? .automatic : .deferred)
        player = made
        return made
    }

    // MARK: Full screen

    /// Opens what's playing full screen.
    func expand() {
        guard programme != nil, player != nil, phase == .preview || phase == .returning else { return }
        // Nobody opens a title to watch it wait.
        waitingToStart?()
        phase = .expanding
        #if os(iOS)
        turnsTo = PlayerOrientationCoordinator.shared.openingSide
        #endif
        move(toFillScreen: true) { [weak self] in self?.pictureFilledTheScreen() }
    }

    /// The picture has stopped growing. On iPhone the screen turns under it
    /// before the player opens.
    private func pictureFilledTheScreen() {
        #if os(iOS)
        let orientation = PlayerOrientationCoordinator.shared
        guard let side = turnsTo else {
            orientation.activatePlayer()
            return openPlayer()
        }
        moves += 1
        let move = moves
        UIView.performWithoutAnimation { orientation.activatePlayer(turningTo: side) }
        Task { @MainActor [weak self] in
            let turned = await self?.waitForTheScreen { $0.width > $0.height }
            guard let self, self.moves == move, self.phase == .expanding else { return }
            // A screen that wouldn't turn gets its picture upright.
            withAnimation(turned == true ? nil : Self.motion()) { self.turnsTo = nil }
            self.openPlayer()
        }
        #else
        openPlayer()
        #endif
    }

    private func openPlayer() {
        guard let player else { return }
        phase = .fullScreen
        player.programmeOpenedFullScreen()
        #if os(tvOS)
        // Once, now the picture has stopped growing.
        player.matchDisplayAtFullScreen()
        #endif
        // The controls say what's on, and go again by themselves. A turn
        // later, so they're there to be shown.
        Task { @MainActor [weak self, weak player] in
            guard let self, self.phase == .fullScreen, self.hasPicture else { return }
            player?.revealControls()
        }
    }

    /// Closes full screen. The title plays on in the preview.
    func returnToPreview() {
        guard phase == .fullScreen || phase == .expanding, let player else { return }
        phase = .returning
        moves += 1
        let move = moves
        let state = player.programmeLeftFullScreen()
        #if os(iOS)
        let orientation = PlayerOrientationCoordinator.shared
        if let side = orientation.sideToStandUpFrom { turnsTo = side }
        orientation.deactivatePlayer()
        #endif
        Task { @MainActor [weak self] in
            #if os(tvOS)
            let isSeen = await player.restDisplay()
            #else
            await self?.waitForThePage()
            let isSeen = true
            #endif
            guard let self, self.moves == move, self.phase == .returning else { return }
            self.move(toFillScreen: false, animated: isSeen) { [weak self] in
                self?.phase = .preview
                #if os(iOS)
                self?.turnsTo = nil
                #endif
            }
        }
        switch state {
        case .playing: break
        case .ended: playerReachedEnd(sleepTimerStopped: false)
        case .failed: moveOn(from: programme)
        }
    }

    /// The mock-up's curve and times.
    private static func motion() -> Animation? {
        #if os(tvOS)
        let seconds = 0.56
        #else
        let seconds = 0.46
        #endif
        return UIAccessibility.isReduceMotionEnabled ? nil : .timingCurve(0.22, 0.8, 0.24, 1, duration: seconds)
    }

    /// Moves the picture and calls `finished` once it stands still. A move
    /// that another one overtakes never finishes.
    private func move(toFillScreen fills: Bool, animated: Bool = true, finished: @escaping @MainActor () -> Void) {
        moves += 1
        let move = moves
        let done: @MainActor () -> Void = { [weak self] in
            guard let self, self.moves == move else { return }
            self.moves += 1
            finished()
        }
        guard animated, fills != fillsScreen, let motion = Self.motion() else {
            fillsScreen = fills
            done()
            return
        }
        withAnimation(motion) {
            fillsScreen = fills
        } completion: {
            done()
        }
        // SwiftUI may drop a completion when the page goes at the same moment.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            done()
        }
    }

    #if os(iOS)
    /// The page has to stand still before the picture shrinks into it. A
    /// screen that lies on its side stands up first, with the picture still
    /// covering it. The status bar comes back as well, which can move a page.
    private func waitForThePage() async {
        if turnsTo != nil { _ = await waitForTheScreen { $0.height > $0.width } }
        try? await Task.sleep(for: .milliseconds(50))
    }

    /// Waits until the picture has been laid out in a screen of that shape.
    /// False when the screen doesn't take it.
    private func waitForTheScreen(_ isReady: (CGSize) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(700))
        while !isReady(screen) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return true
    }
    #endif

    // MARK: The clock

    /// Writes only what changed, so a page isn't redrawn on every report.
    private func describe(position: Double, duration: Double) {
        guard let programme, position.isFinite, duration.isFinite, duration > 0 else { return }
        let minutes = max(0, Int(((duration - position) / 60).rounded(.up)))
        if minutes != minutesLeft { minutesLeft = minutes }
        let behind = Date.now.timeIntervalSince(programme.start) - position
        // One that began ahead has that much to lose before it's behind.
        let isWith = behind > beganBehind - Self.timetableTolerance
            && behind < max(beganBehind, 0) + Self.timetableTolerance
        if isWith != isWithTimetable { isWithTimetable = isWith }
    }

    /// A title that starts with the timetable, or before its time because
    /// the one it followed had ended, is measured from wherever that put it.
    /// Any other is only with it if that's where it happens to be.
    private func settleClock(startingAt position: Double, after wait: TimeInterval = 0, isWithTimetable isWith: Bool) {
        beganBehind = 0
        guard let programme else { return }
        let ranAhead = programme.start > .now && programme.start > runBegan ?? programme.start
        let behind = Date.now.timeIntervalSince(programme.start) + wait - position
        if isWith || ranAhead, behind < Self.timetableTolerance { beganBehind = behind }
    }

    /// While a title is paused the timetable moves on without it, and nothing
    /// is reported. Looking every few seconds is enough to notice.
    private func watchClock() {
        guard clock == nil else { return }
        clock = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                if self.isPaused, let player = self.player {
                    self.describe(position: player.currentTime, duration: player.duration)
                }
            }
        }
    }

    // MARK: Leaving the app

    private struct LeftOnScreen {
        let programme: LiveProgramme
        let runBegan: Date?
        let position: Double
        let wasWithTimetable: Bool
        let isFullScreen: Bool
    }

    /// Vivid went to the background, or Apple TV to sleep. At full screen
    /// what plays on is the normal player's business. The preview belongs to
    /// a page nobody can see, so its title ends. `returnedToApp` picks either
    /// up again. A title that was paused stays as it is.
    func leftApp() {
        guard let programme, let player, !isPaused else { return }
        let left = LeftOnScreen(programme: programme, runBegan: runBegan, position: player.currentTime,
                                wasWithTimetable: isWithTimetable, isFullScreen: phase == .fullScreen)
        if phase == .fullScreen {
            leftOnScreen = left
            return
        }
        guard phase == .preview else { return }
        #if os(iOS)
        guard !PictureInPictureCoordinator.shared.ownsEngagedSession(player) else { return }
        #endif
        stop()
        leftOnScreen = left
    }

    /// Back in Vivid, perhaps hours later. A viewer who was with the
    /// timetable joins the channel where it is now. Anyone else finds the
    /// title where they left it. Nobody pressed Play, so it opens paused
    /// during a call.
    func returnedToApp() {
        guard let left = leftOnScreen else { return }
        leftOnScreen = nil
        let current = onNow(left.programme.channelID, playing: left.programme, runBegan: left.runBegan)
        if left.isFullScreen {
            // It may have played on without the picture, or in Picture in
            // Picture, and still be with the timetable.
            guard phase == .fullScreen, let player else { return }
            describe(position: player.currentTime, duration: player.duration)
            guard left.wasWithTimetable, !isWithTimetable, let current else { return }
            begin(current, at: .timetable, startOrigin: .automatic)
            return
        }
        // Who's watching is asked first, and may change whose Live this is.
        guard phase == .idle, !asksWhoIsWatching() else { return }
        let ranAhead = current?.id == left.programme.id && left.programme.start > .now
        if left.wasWithTimetable, !ranAhead, let current {
            begin(current, at: .timetable, startOrigin: .automatic)
        } else {
            begin(left.programme, at: .position(left.position), run: left.runBegan, startOrigin: .automatic)
        }
    }

    /// The channel playing in the preview has been removed. One at full
    /// screen plays on until the viewer comes back to the page.
    var hasLostItsChannel: Bool {
        guard phase == .preview, let channelID else { return false }
        return !timetable.channels().contains(channelID)
    }
}

#if DEBUG
extension LivePlayback {
    /// Test seams: time passes without waiting for it.
    func shiftProgrammeForTesting(by seconds: TimeInterval) {
        runBegan = runBegan?.addingTimeInterval(seconds)
        programme = programme.map {
            LiveProgramme(channelID: $0.channelID, start: $0.start.addingTimeInterval(seconds),
                          end: $0.end.addingTimeInterval(seconds), title: $0.title, episode: $0.episode)
        }
    }

    func describeForTesting(position: Double, duration: Double) {
        describe(position: position, duration: duration)
    }
}
#endif

// MARK: - What the player asks and says

extension LivePlayback: PlayerProgramme {
    var isPreview: Bool { phase != .fullScreen }

    var following: ProgrammeEntry? { programme.flatMap(follower).map(ProgrammeEntry.init) }

    /// The channel's title after `programme`. One that ended long ago, after
    /// a pause, can have fallen off the timetable: then it's what's on now.
    private func follower(of programme: LiveProgramme) -> LiveProgramme? {
        timetable.after(programme) ?? timetable.current(programme.channelID)
    }

    /// Only a title that ends by itself hands over to the timetable. The
    /// viewer's Play Now starts the next one from its beginning.
    func startOfFollowing(automatically: Bool) -> (position: Double, wait: TimeInterval) {
        guard automatically, isWithTimetable, let next = programme.flatMap(follower) else { return (0, 0) }
        return timetablePoint(of: next)
    }

    func playerMovedOn(to entry: ProgrammeEntry, at position: Double, automatically: Bool) {
        guard let programme, let next = follower(of: programme), next.id == entry.slotID else { return }
        starts += 1
        let staysWithTimetable = automatically && isWithTimetable
        self.programme = next
        hasPicture = false
        artworkStandsIn = false
        settleClock(startingAt: position, isWithTimetable: staysWithTimetable)
        describe(position: position, duration: next.seconds)
    }

    func playerShowedPicture() {
        failuresInARow = 0
        if !hasPicture { hasPicture = true }
        if artworkStandsIn { artworkStandsIn = false }
    }

    func playerReached(_ position: Double, of duration: Double) {
        guard hasPicture else { return }
        describe(position: position, duration: duration)
    }

    func playerReachedEnd(sleepTimerStopped: Bool) {
        guard !sleepTimerStopped, let ended = programme, let next = follower(of: ended) else {
            stop()
            return
        }
        begin(next, at: isWithTimetable ? .timetable : .position(0), followingOn: true, startOrigin: .automatic)
    }

    func playerFailed(_ failure: ProgrammeFailure, message: String) {
        guard let failed = programme else { return }
        if failure == .title { timetable.couldNotPlay(failed) }
        // At full screen the player's own Next Up or Retry takes it from here.
        guard isPreview else { return }
        failuresInARow += 1
        let gone = failure == .service || failuresInARow >= Self.failuresBeforeStopping
        let start = starts
        // The player is still closing the title that failed.
        Task { @MainActor [weak self] in
            guard let self, self.starts == start else { return }
            if gone { self.stop(saying: message) } else { self.moveOn(from: failed) }
        }
    }

    func lastPictureIsCovered() async {
        guard let covered else { return }
        try? await Task.sleep(until: covered, clock: .continuous)
    }

    /// Leaves a title that can't play for what's on now, or for what follows
    /// when that is still the same title.
    private func moveOn(from failed: LiveProgramme?) {
        guard let failed else { return stop() }
        if let current = onNow(failed.channelID), current.contentID != failed.contentID {
            begin(current, at: .timetable, startOrigin: .automatic)
        } else if let next = timetable.after(failed) {
            begin(next, at: .position(0), run: runBegan, startOrigin: .automatic)
        } else {
            stop()
        }
    }
}

extension ProgrammeEntry {
    init(_ programme: LiveProgramme) {
        let title = programme.title
        let episode = programme.episode
        self.init(
            slotID: programme.id,
            episode: PlayerNextUpEpisode(
                contentId: programme.contentID,
                seriesId: episode == nil ? nil : title.id,
                seriesTitle: episode == nil ? nil : title.title,
                seasonNumber: episode?.season ?? 0,
                episodeNumber: episode?.number ?? 0,
                title: episode?.title ?? title.title,
                overview: episode == nil ? title.overview : episode?.overview,
                runtime: (programme.seconds / 60).isFinite ? Int((programme.seconds / 60).rounded()) : nil,
                stillUrl: episode?.stillURL,
                stillThumbhash: episode?.stillThumbhash,
                airDate: nil,
                offlineDownloadId: nil
            ),
            isMovie: episode == nil,
            artwork: PlayerNextUpTitleArtwork(
                titleId: title.id, title: title.title, logoUrl: title.logoURL,
                backdropUrl: title.backdropURL, backdropThumbhash: title.backdropThumbhash
            ),
            posterURL: title.posterURL
        )
    }
}
