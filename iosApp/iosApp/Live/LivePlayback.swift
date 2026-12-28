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
    /// Where the title was asked to start. Until it has a picture the player
    /// still says where the last one had got to.
    @ObservationIgnored private var startsAt = 0.0
    /// The same title at the times it's really on, which is what a page
    /// shows. Files aren't as long as they're listed, and one title starts as
    /// the one before ends, so a channel left playing drifts from its
    /// timetable. Changes when the title does, or the viewer moves in it.
    private(set) var airing: LiveProgramme?
    /// Still with the channel: the viewer has left it to run. Pausing,
    /// rewinding, skipping ahead or starting over leaves it, and Back to Live
    /// returns to it. Drifting from the timetable isn't leaving, however far.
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
        var on: @MainActor (_ channelID: String, Date) -> LiveProgramme?
        var after: @MainActor (LiveProgramme) -> LiveProgramme?
        var couldNotPlay: @MainActor (LiveProgramme) -> Void

        @MainActor static let store = Timetable(
            channels: { LiveStore.shared.channels.map(\.id) },
            on: { LiveStore.shared.programme($0, at: $1) },
            after: { LiveStore.shared.programme(after: $0) },
            couldNotPlay: { LiveStore.shared.couldNotPlay($0) }
        )
    }

    /// How far the viewer may move from the channel and still be with it.
    static let timetableTolerance: TimeInterval = 45
    /// How far behind its timetable a channel left playing may fall before it
    /// passes titles over to catch up.
    static let furthestBehind: TimeInterval = 15 * 60
    /// Closer to its listed time than this, a title is on time.
    static let airingSlack: TimeInterval = 10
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
    /// What the player was last told follows, for when it moves on to it.
    @ObservationIgnored private var offered: LiveProgramme?
    /// When that fade is over. The picture under it stays up until then.
    @ObservationIgnored private var covered: ContinuousClock.Instant?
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

    /// What a channel has on now. That's the timetable's title, except when
    /// it has already ended here and the channel has moved on. Then what
    /// followed it is what's on.
    private func onNow(_ id: String, playing: LiveProgramme?, runBegan: Date?) -> LiveProgramme? {
        guard let listed = timetable.on(id, .now) else { return nil }
        guard let playing, let runBegan, playing.channelID == id, isListed(playing),
              listed.start >= runBegan, listed.start < playing.start else { return listed }
        return playing
    }

    /// Its place is still in the timetable, which a shuffle or an edit can
    /// have changed.
    private func isListed(_ programme: LiveProgramme) -> Bool {
        let there = timetable.on(programme.channelID, programme.start)
        return there?.id == programme.id && there?.contentID == programme.contentID
    }

    private func onNow(_ id: String) -> LiveProgramme? { onNow(id, playing: programme, runBegan: runBegan) }

    /// A press on a channel or what's on it. The first plays it in the
    /// preview at the timetable's point, the second opens it full screen: the
    /// guide shows what's really playing there, so that's what opens.
    func press(channel id: String) {
        if channelID == id { return expand() }
        if let current = onNow(id) { begin(current, at: .timetable) }
    }

    /// A later title from the guide, from its beginning.
    func play(_ programme: LiveProgramme) {
        // The same place in the timetable can hold another title by now.
        if let own = self.programme, own.id == programme.id, own.contentID == programme.contentID { return expand() }
        // The guide moves the title after the one that's playing to when it
        // can really start.
        let listed = programme.listedStart.flatMap { timetable.on(programme.channelID, $0) }
        let isSame = listed?.id == programme.id && listed?.contentID == programme.contentID
        begin(isSame ? listed ?? programme : programme, at: .position(0))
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

    /// The channel was shuffled or edited. What's playing may have no place
    /// in its new timetable, and then it joins that.
    func timetableChanged(channel id: String) {
        guard channelID == id, let programme, !isListed(programme) else { return }
        // Unwatched Only can leave nothing at all.
        guard let current = timetable.on(id, .now) else { return stop() }
        begin(current, at: .timetable)
    }

    func togglePause() { player?.togglePlayPause() }

    /// Stops playback and empties the preview.
    func stop() { stop(saying: nil) }

    private func stop(saying message: String?) {
        starts += 1
        moves += 1
        clock?.cancel()
        clock = nil
        leftOnScreen = nil
        failuresInARow = 0
        failure = message
        phase = .idle
        fillsScreen = false
        #if os(iOS)
        turnsTo = nil
        #endif
        programme = nil
        airing = nil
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

    private enum StartPoint {
        /// Where the timetable is in it.
        case timetable
        case position(Double)
    }

    /// Every title starts here, in the one player. `followingOn` keeps the
    /// viewer's picks from the title before. `run` is when the run of titles
    /// it carries on began, nil for a title that starts one. With `leftToRun`
    /// it's the channel moving by itself, so the viewer is still with it.
    private func begin(_ next: LiveProgramme, at point: StartPoint, followingOn: Bool = false, leftToRun: Bool = false,
                       run: Date? = nil, startOrigin: PlaybackStartOrigin? = nil) {
        starts += 1
        if !followingOn, next.id != programme?.id { runBegan = run ?? next.start }
        leftOnScreen = nil
        failure = nil
        programme = next
        hasPicture = false
        followsOn = followingOn
        artworkStandsIn = true
        let fades = followingOn && next.title.backdropURL != nil && !UIAccessibility.isReduceMotionEnabled
        covered = fades ? .now + .seconds(Self.followingFade) : nil
        if phase == .idle { phase = .preview }
        var position: Double
        var staysWith = leftToRun
        switch point {
        case .timetable:
            // A press joins the title where it is, to the second.
            position = min(max(0, Date.now.timeIntervalSince(next.start)), next.seconds)
            staysWith = true
        case .position(let seconds):
            position = seconds
        }
        if position < 1 { position = 0 }
        startsAt = position
        settleClock(startingAt: position, leftToRun: staysWith)
        describe(position: position, duration: next.seconds)
        watchClock()
        currentPlayer().playProgramme(ProgrammeEntry(next), at: position, followingOn: followingOn,
                                      startOrigin: startOrigin ?? .viewer(VividPlaybackHold.shared.viewerStamp()))
    }

    private func currentPlayer() -> PlayerViewModel {
        if let player, !player.isDisposed { return player }
        #if os(iOS)
        // A video left in its own window ends, as it does for any new one.
        // A player that opens full screen sees to that by taking the window
        // over, which the preview never does.
        PictureInPictureCoordinator.shared.endEngagedSession()
        #endif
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
        placeOnTheClock(position: position, duration: duration)
    }

    /// A title the channel moved to by itself, or that began before its time
    /// because the one it followed had ended, is measured from wherever that
    /// put it. Any other is only with the channel if that's where it happens
    /// to be.
    private func settleClock(startingAt position: Double, leftToRun: Bool) {
        beganBehind = 0
        guard let programme else { return }
        let ranAhead = programme.start > .now && programme.start > runBegan ?? programme.start
        if leftToRun || ranAhead { beganBehind = Date.now.timeIntervalSince(programme.start) - position }
    }

    /// When the title is really on, as though it had played straight through.
    /// Seconds of difference are let go, so a page isn't redrawn for them.
    private func placeOnTheClock(position: Double, duration: Double) {
        guard let programme else { return }
        var start = Date.now.addingTimeInterval(-position)
        var end = start.addingTimeInterval(duration)
        func isNear(_ one: Date, _ other: Date, within seconds: TimeInterval) -> Bool {
            abs(one.timeIntervalSince(other)) < seconds
        }
        if isNear(start, programme.start, within: Self.airingSlack) { start = programme.start }
        if isNear(end, programme.end, within: Self.airingSlack) { end = programme.end }
        if let airing, airing.id == programme.id, isNear(airing.start, start, within: Self.airingSlack / 2),
           isNear(airing.end, end, within: Self.airingSlack / 2) { return }
        let isOnTime = start == programme.start && end == programme.end
        airing = isOnTime ? programme : programme.airing(from: start, to: end)
    }

    /// A channel's titles from the timetable as they really run for this
    /// viewer, for its row in the guide. What's playing leads, and what
    /// follows can't start before it ends. The rest of the evening keeps its
    /// listed times, so a small drift moves nothing. A title about to start
    /// early keeps its place too, but has its whole length left when it does.
    func asItAirs(_ listed: [LiveProgramme], on channelID: String) -> [LiveProgramme] {
        guard let programme, let airing, airing.channelID == channelID else { return listed }
        if airing.listedStart == nil, listed.first?.id == airing.id { return listed }
        guard let next = follower(of: programme) else { return [airing] }
        guard next.start < airing.end else {
            let early = next.start.timeIntervalSince(airing.end)
            let later = listed.filter { $0.start >= next.start }
            // A title picked from later on: what follows it starts as it ends,
            // hours before its listed time, and so on down the evening.
            if early >= next.seconds / 2 {
                return [airing] + (later.first?.id == next.id ? later : [next] + later).map {
                    $0.airing(from: $0.start.addingTimeInterval(-early), to: $0.end.addingTimeInterval(-early))
                }
            }
            guard later.first?.id == next.id, early > 0 else { return [airing] + later }
            return [airing, next.airing(from: next.start, to: next.end.addingTimeInterval(-early))] + later.dropFirst()
        }
        // Mostly still on when it starts, late. Otherwise it has its own time.
        let left = next.end.timeIntervalSince(airing.end)
        let end = left > next.seconds / 2 ? next.end : airing.end.addingTimeInterval(next.seconds)
        return [airing, next.airing(from: airing.end, to: end)] + listed.filter { $0.start >= max(end, next.end) }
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
        let airing: LiveProgramme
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
        guard let programme, let player, !isPaused, phase != .idle else { return }
        // A picture on its way counts as where it's going.
        let isFullScreen = phase == .fullScreen || phase == .expanding
        let left = LeftOnScreen(programme: programme, airing: airing ?? programme, runBegan: runBegan,
                                position: hasPicture ? player.currentTime : startsAt,
                                wasWithTimetable: isWithTimetable, isFullScreen: isFullScreen)
        if isFullScreen {
            leftOnScreen = left
            return
        }
        #if os(iOS)
        guard !PictureInPictureCoordinator.shared.ownsEngagedSession(player) else { return }
        #endif
        stop()
        leftOnScreen = left
    }

    /// Back in Vivid, perhaps hours later. A viewer who was with the channel
    /// finds it where it has got to: the same title further on, or what's on
    /// now. Anyone else finds the title where they left it. Nobody pressed
    /// Play, so it opens paused during a call.
    func returnedToApp() {
        guard let left = leftOnScreen else { return }
        leftOnScreen = nil
        let current = onNow(left.programme.channelID, playing: left.programme, runBegan: left.runBegan)
        if left.isFullScreen {
            // It may have played on without the picture, or in Picture in
            // Picture, and still be with the timetable.
            guard phase == .fullScreen || phase == .expanding, let player else { return }
            guard hasPicture else { return }
            describe(position: player.currentTime, duration: player.duration)
            guard left.wasWithTimetable, !isWithTimetable, let current else { return }
            begin(current, at: .timetable, startOrigin: .automatic)
            return
        }
        // Who's watching is asked first, and may change whose Live this is.
        guard phase == .idle, !asksWhoIsWatching() else { return }
        guard left.wasWithTimetable else {
            begin(left.programme, at: .position(left.position), run: left.runBegan, startOrigin: .automatic)
            return
        }
        let isListed = isListed(left.programme)
        if isListed, left.airing.isOn(at: .now) {
            begin(left.programme, at: .position(Date.now.timeIntervalSince(left.airing.start)), leftToRun: true,
                  run: left.runBegan, startOrigin: .automatic)
        } else if let current, !isListed || current.id != left.programme.id {
            begin(current, at: .timetable, startOrigin: .automatic)
        } else if let next = timetable.after(left.programme) {
            // It ended while Vivid was away, before its listed time.
            begin(next, at: .position(0), leftToRun: true, run: left.runBegan, startOrigin: .automatic)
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
        programme = programme?.shiftedForTesting(by: seconds)
        airing = airing?.shiftedForTesting(by: seconds)
        leftOnScreen = leftOnScreen.map {
            LeftOnScreen(programme: $0.programme.shiftedForTesting(by: seconds), airing: $0.airing.shiftedForTesting(by: seconds),
                         runBegan: $0.runBegan?.addingTimeInterval(seconds), position: $0.position,
                         wasWithTimetable: $0.wasWithTimetable, isFullScreen: $0.isFullScreen)
        }
    }

    func describeForTesting(position: Double, duration: Double) {
        describe(position: position, duration: duration)
    }
}

extension LiveProgramme {
    func shiftedForTesting(by seconds: TimeInterval) -> LiveProgramme {
        LiveProgramme(channelID: channelID, start: start.addingTimeInterval(seconds), end: end.addingTimeInterval(seconds),
                      title: title, episode: episode, listedStart: listedStart?.addingTimeInterval(seconds))
    }
}
#endif

// MARK: - What the player asks and says

extension LivePlayback: PlayerProgramme {
    var isPreview: Bool { phase != .fullScreen }

    var following: ProgrammeEntry? {
        offered = programme.flatMap(follower)
        return offered.map(ProgrammeEntry.init)
    }

    /// The channel's title after `programme`, which starts from its beginning
    /// as that one ends, whatever its listed time. One that ended long ago,
    /// after a pause, can have fallen off the timetable: then it's what's on
    /// now.
    ///
    /// A channel left to run that has fallen far behind catches up here, and
    /// only here: it moves to the title listed nearest to now. That's never
    /// the title that has just ended.
    private func follower(of programme: LiveProgramme) -> LiveProgramme? {
        guard timetable.channels().contains(programme.channelID),
              let next = timetable.after(programme) ?? timetable.on(programme.channelID, .now) else { return nil }
        guard isWithTimetable, let end = airing?.end, end.timeIntervalSince(next.start) > Self.furthestBehind,
              let on = timetable.on(programme.channelID, end) else { return next }
        let near = [on, timetable.after(on)].compactMap { $0 }.filter { $0.contentID != programme.contentID }
        return near.min { abs($0.start.timeIntervalSince(end)) < abs($1.start.timeIntervalSince(end)) } ?? next
    }

    func playerMovedOn(to entry: ProgrammeEntry) {
        guard programme != nil, let next = offered, ProgrammeEntry(next) == entry else { return }
        starts += 1
        let staysWith = isWithTimetable
        self.programme = next
        hasPicture = false
        startsAt = 0
        artworkStandsIn = false
        settleClock(startingAt: 0, leftToRun: staysWith)
        describe(position: 0, duration: next.seconds)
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
        begin(next, at: .position(0), followingOn: true, leftToRun: isWithTimetable, startOrigin: .automatic)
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
    /// when that is still the same title. One the viewer pressed for joins the
    /// timetable, and one the channel moved to by itself starts the next from
    /// its beginning.
    private func moveOn(from failed: LiveProgramme?) {
        guard let failed else { return stop() }
        let byItself = followsOn && isWithTimetable
        if let current = onNow(failed.channelID), current.contentID != failed.contentID {
            begin(current, at: followsOn ? .position(0) : .timetable, followingOn: followsOn, leftToRun: byItself,
                  startOrigin: .automatic)
        } else if let next = timetable.after(failed) {
            begin(next, at: .position(0), followingOn: followsOn, leftToRun: byItself, run: runBegan,
                  startOrigin: .automatic)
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
