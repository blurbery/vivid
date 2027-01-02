import Foundation
import Observation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Live TV on the Live page: which of a playlist's channels is on, whether
/// it's in the preview or at full screen, and why it stopped.
///
/// `LivePlayback` is the same thing for Vivid's own channels, on the normal
/// player. Neither knows how the other works. Only one of them ever has the
/// picture and sound: starting a playlist's channel stops Vivid's own, and
/// this stops as soon as Vivid's own starts.
///
/// The preview and full screen are two sizes of one picture, so going between
/// them opens nothing. `LiveBroadcastHost` shows it.
///
/// In multiview it's still one channel: `player` is always the large picture,
/// and the page, Picture in Picture, Now Playing and leaving the app go by that
/// alone. `LiveMultiview` has the others.
@MainActor
@Observable
final class LiveBroadcastPlayback {
    static let shared = LiveBroadcastPlayback()

    enum Phase: Equatable {
        case idle
        case preview
        /// Growing to full screen.
        case expanding
        case fullScreen
        /// Shrinking back to the preview.
        case returning
    }

    /// The channel in one word, for the page.
    ///
    /// Until a channel has a picture the preview is the page's to draw, such
    /// as with the channel's logo: nothing covers its slot while `hasPicture`
    /// is false.
    enum State: Equatable {
        case off
        /// Pressed, and no picture yet.
        case opening
        case playing
        case paused
        /// It dropped out, and is being opened again by itself.
        case reconnecting
        /// Why it stopped. In the preview nothing is on any more; full screen
        /// offers Retry.
        case failed(String)
    }

    private(set) var phase = Phase.idle
    /// Nil while idle.
    private(set) var player: LiveBroadcastPlayer?
    /// The other channels beside it. Nil until the viewer asks for them.
    private(set) var multiview: LiveMultiview?
    /// Goes up with each channel that begins with nothing on, and not when the
    /// pictures of multiview change places.
    private(set) var sitting = 0
    /// What the channel has on, or its name for an hour when nothing is known.
    private(set) var programme: LiveProgramme?
    @ObservationIgnored private var shownName: String?
    /// Whole minutes left of it, rounded up.
    private(set) var minutesLeft = 0
    /// Why the preview went empty by itself. Cleared as the next one starts.
    private(set) var failure: String?
    /// Where the picture is, or is on its way to. Changes with the animation
    /// that moves it.
    private(set) var fillsScreen = false
    /// The guide is open at full screen: the picture is smaller, with the
    /// channels under it. Changes with the animation that moves it.
    private(set) var showsGuide = false
    /// From when it's asked to open or close until the picture stands still.
    @ObservationIgnored private var isGuideMoving = false
    #if os(iOS)
    /// The rotation lock from before it opened, and the screen that was on.
    @ObservationIgnored private var lockUnderGuide: (lock: UIInterfaceOrientationMask, screen: CGSize)?
    #endif
    #if os(iOS)
    /// The side of an iPhone the picture turns to on its own way to full
    /// screen, while the screen and the page stay upright.
    private(set) var turnsTo: UIInterfaceOrientationMask?
    /// The screen as the picture was last laid out in it.
    @ObservationIgnored var screen = CGSize.zero
    /// The window was opened from full screen with its own button, so that's
    /// where the viewer goes back to from it.
    @ObservationIgnored private var windowReturnsToFullScreen = false
    #endif

    /// The channel that's on, in the preview or at full screen.
    var channel: LiveBroadcast? { player?.channel }
    var channelID: String? { channel?.id }
    var state: State {
        guard let player else { return failure.map(State.failed) ?? .off }
        return switch player.stage {
        case .opening: .opening
        case .playing: player.isPaused ? .paused : .playing
        case .reconnecting: .reconnecting
        case .failed(let message): .failed(message)
        }
    }
    /// False until its first picture, and while it's being opened again.
    var hasPicture: Bool { player?.hasPicture == true }
    /// Whether the page has live TV on it at all.
    var isOffered: Bool { feed.hasPlaylists() }
    var isFullScreen: Bool { phase == .expanding || phase == .fullScreen || phase == .returning }

    @ObservationIgnored let feed: LiveBroadcastFeed
    @ObservationIgnored let patience: LiveBroadcastPlayer.Patience
    /// Nil until multiview has been opened.
    @ObservationIgnored private var multiviewMemory: LiveMultiviewMemory?
    @ObservationIgnored private let better = LiveBroadcastBetter()
    /// Vivid's own channels. Not touched until one of a playlist's plays.
    @ObservationIgnored private let own: @MainActor () -> LivePlayback
    @ObservationIgnored private let setUp: @MainActor (LiveBroadcastPlayer) -> Void
    @ObservationIgnored var asksWhoIsWatching: @MainActor () -> Bool = { TVSavedAccountStore.shared.showsSelector }
    /// Goes up with every move, so one that's overtaken never finishes.
    @ObservationIgnored private var moves = 0
    /// Goes up just after each animated change, and the pictures read it. Two
    /// such changes at once, as when multiview opens with a channel to add,
    /// can have SwiftUI draw the second before it's made and never again, and
    /// the new picture would stay off the screen.
    private(set) var afterwards = 0
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var left: Left?
    /// Whose the channel that's on was when it was chosen.
    @ObservationIgnored private var account: [String]?
    @ObservationIgnored private var isWatchingOwn = false
    /// What Past Programmes knows of a channel, which goes further back than
    /// the guide.
    @ObservationIgnored private var pastProgrammes: (key: [String], list: [LivePastProgramme])?
    /// The programmes that wouldn't play, by channel, since one last did.
    private var pastFailures: [[String]: Set<Date>] = [:]
    #if os(tvOS)
    /// The TV's change of mode while the picture grows or shrinks.
    @ObservationIgnored private let displayChange = DisplayModeChange {}
    @ObservationIgnored private var hasMatchedDisplay = false
    @ObservationIgnored private var display = LiveBroadcastDisplayPlan()
    #endif

    private struct Left {
        let channel: LiveBroadcast
        let account: [String]?
        let isFullScreen: Bool
        let at: Date
        let played: TimeInterval
        /// Where it had got to, nil at live.
        let moment: Date?
        let wentBack: Bool
    }

    /// Tests give it a playlist, a clock and Live of their own.
    init(feed: LiveBroadcastFeed? = nil, patience: LiveBroadcastPlayer.Patience = .init(),
         own: (@MainActor () -> LivePlayback)? = nil, setUp: @escaping @MainActor (LiveBroadcastPlayer) -> Void = { _ in }) {
        self.feed = feed ?? .store
        self.patience = patience
        self.own = own ?? { LivePlayback.shared }
        self.setUp = setUp
    }

    // MARK: Choosing what plays

    /// A press on a channel, or on what's on it. The first plays it in the
    /// preview, the second opens it full screen. It means the channel at live,
    /// so one the viewer went back on goes there first. One that's behind only
    /// because they paused it keeps their place.
    func press(_ channel: LiveBroadcast) {
        if channelID == channel.id { return player?.wentBack == true ? backToLive() : expand() }
        tune(to: channel, startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp()))
    }

    /// A press on something that has been on. The first plays it in the
    /// preview, the second opens it full screen. `list` is the rest of the
    /// channel's past, which names what comes after it.
    func press(_ programme: LivePastProgramme, among list: [LivePastProgramme] = [], on channel: LiveBroadcast) {
        if channelID == channel.id, let player, player.isInPast, let moment = player.moment,
           programme.start <= moment, moment < programme.end { return expand() }
        tune(to: channel, startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp()), from: programme.start,
             among: list.contains { $0.id == programme.id } ? list : list + [programme])
    }

    /// Whether the channel's past can be played.
    func hasPast(_ channel: LiveBroadcast) -> Bool { feed.reach(channel) != nil }

    /// Whether what's on a channel now can be played from its start.
    func canStartOver(_ channel: LiveBroadcast) -> Bool {
        if channelID == channel.id, let player { return player.canStartOver }
        return startOfWhatsOn(channel) != nil
    }

    /// Plays what's on a channel from its start, in the preview or wherever it
    /// already is.
    func startOver(_ channel: LiveBroadcast) {
        if channelID == channel.id, let player { return player.startOver() }
        guard let start = startOfWhatsOn(channel) else { return }
        tune(to: channel, startOrigin: .viewer(VividPlaybackHold.shared.viewerStamp()), from: start)
    }

    private func startOfWhatsOn(_ channel: LiveBroadcast) -> Date? {
        guard let reach = feed.reach(channel), let show = feed.programme(channel, .now), !show.isFiller else { return nil }
        let ago = Date.now.timeIntervalSince(show.start)
        return ago >= LiveJump.joinsLive && ago <= reach ? show.start : nil
    }

    func backToLive() { player?.backToLive() }

    /// Two different programmes in a row wouldn't play, so the service may be
    /// having a bad hour.
    func pastSeemsDown(_ channel: LiveBroadcast) -> Bool { (pastFailures[Self.key(channel.id, feed.account(channel))]?.count ?? 0) > 1 }

    /// A channel on one account. Its playlist can be signed in to another,
    /// where the same number is another channel.
    private static func key(_ channelID: String, _ account: [String]?) -> [String] { [channelID] + (account ?? []) }

    private func tune(to channel: LiveBroadcast, startOrigin: PlaybackStartOrigin, from moment: Date? = nil,
                      goesBack: Bool = true, among list: [LivePastProgramme]? = nil) {
        if let list { pastProgrammes = (Self.key(channel.id, feed.account(channel)), list) }
        if let multiview, multiview.large?.id != channel.id { endMultiview(comesBack: false) }
        multiviewMemory?.forget(unlessItHas: channel.id)
        multiviewMemory?.closeLeavers()
        left = nil
        failure = nil
        programme = nil
        account = feed.account(channel)
        multiview?.large?.login = account
        if phase == .idle { phase = .preview }
        #if os(tvOS)
        if channelID != channel.id { display = LiveBroadcastDisplayPlan() }
        #endif
        let player = player ?? newPlayer()
        player.tune(to: channel, startOrigin: startOrigin, from: moment, goesBack: goesBack)
        describe()
        watchClock()
    }

    private func newPlayer() -> LiveBroadcastPlayer {
        // One picture and one sound at a time, whoever has them.
        let own = own()
        // Or why it stopped, which stands in the same place.
        if own.phase != .idle || own.failure != nil { own.stop() }
        #if os(iOS)
        PictureInPictureCoordinator.shared.endEngagedSession()
        #endif
        let made = makePlayer()
        player = made
        sitting += 1
        watch(own)
        return made
    }

    /// One for each picture. What it says goes to multiview while it's one of
    /// several.
    func makePlayer() -> LiveBroadcastPlayer {
        let made = LiveBroadcastPlayer(streams: { [weak self] in await self?.streams($0) ?? [] }, allowance: { [weak self] in self?.allowance($0) },
                                       archive: { [weak self] in await self?.archive($0, $1) ?? [] }, reach: feed.reach, patience: patience, better: better)
        made.listener.wentElsewhere = { [weak self] in self?.describe() }
        made.listener.showedPicture = { [weak self, weak made] in
            guard let self, let made else { return }
            if let tile = self.multiview?.tile(of: made) { self.multiview?.showedPicture(tile) }
            guard made.isInPast, let id = made.channel?.id else { return }
            self.pastFailures[Self.key(id, self.account)] = nil
        }
        made.listener.gaveUp = { [weak self, weak made] message in
            guard let self else { return }
            if let made, made.isInPast, let id = made.channel?.id, let start = made.programme?.start {
                self.pastFailures[Self.key(id, self.account), default: []].insert(start)
            }
            // The large one on its way back to the page is nearly alone, and
            // the page says why.
            if let made, let tile = self.multiview?.tile(of: made), made !== self.player || self.phase != .returning { return self.multiview?.gaveUp(tile) ?? () }
            // One that has left multiview plays on while it fades, and its
            // failure is nothing to do with the one that stays.
            guard let made, made === self.player, self.phase != .fullScreen else { return }
            // Full screen has Retry and Back. The preview says why.
            self.stop(saying: message)
        }
        // The engine never changes the TV's mode by itself here. `matchDisplay`
        // does it, once the picture fills the screen.
        made.controller.engine.setDisplayMatching(.deferred)
        made.listener.read = { [weak self, weak made] _ in
            guard let self, let made else { return }
            if let tile = self.multiview?.tile(of: made) { self.multiview?.read(tile) }
            #if os(tvOS)
            if made === self.player { self.matchDisplay() }
            #endif
        }
        made.listener.wasCutOff = { [weak self, weak made] lastArrived in
            guard let multiview = self?.multiview, let tile = made.flatMap(multiview.tile(of:)) else { return }
            multiview.wasCutOff(tile, at: lastArrived)
        }
        // One Play starts them all, wherever it was pressed.
        made.listener.wasPlayed = { [weak self] in self?.multiview?.startAgain() }
        made.listener.fellAsleep = { [weak self] in
            // On its way back to the page already, which ends it.
            guard let self, self.multiview != nil, self.phase != .returning else { return }
            self.arrange { self.endMultiview() }
        }
        setUp(made)
        return made
    }

    /// None once its playlist is on another account, where the same number is
    /// another channel. Retry and a reconnect ask here as well.
    private func streams(_ channel: LiveBroadcast) async -> [URL] {
        guard isStillTheirs(channel) else { return [] }
        let found = await feed.streams(channel)
        return isStillTheirs(channel) ? found : []
    }

    private func isStillTheirs(_ channel: LiveBroadcast) -> Bool {
        feed.account(channel) == (multiview?.tile(channel.id).map(\.login) ?? account)
    }

    /// How many streams the channel's account allows it. In multiview the others
    /// that are open have already been taken off.
    private func allowance(_ channel: LiveBroadcast) -> Int? {
        let said = feed.allowance(channel)
        guard let multiviewMemory, let tile = multiview?.tile(channel.id) else { return said }
        return multiviewMemory.ledger.share(of: tile.id, on: tile.account, saying: said)
    }

    private func archive(_ channel: LiveBroadcast, _ span: LiveArchiveSpan) async -> [URL] {
        guard feed.account(channel) == account else { return [] }
        let found = await feed.archive(channel, span)
        return feed.account(channel) == account ? found : []
    }

    /// Vivid's own channels start in many places. Whichever it was, this stops,
    /// or takes away why it had. Watched only while a playlist's channel plays
    /// or has failed, and once however many have: a watch can't be called off,
    /// so one for each player would keep them all.
    private func watch(_ own: LivePlayback) {
        guard !isWatchingOwn else { return }
        isWatchingOwn = true
        withObservationTracking {
            _ = own.phase
            _ = own.failure
        } onChange: { [weak self, weak own] in
            // Called before the new value is stored, and only once.
            Task { @MainActor [weak self, weak own] in
                guard let self else { return }
                self.isWatchingOwn = false
                guard let own, self.player != nil || self.failure != nil else { return }
                if own.phase != .idle || own.failure != nil { self.stop() } else { self.watch(own) }
            }
        }
    }

    /// There's no pausing in multiview, only starting again after a call.
    func togglePause() {
        if let multiview, multiview.stage != .fullScreen { multiview.startAgain() } else { player?.togglePause() }
    }

    /// Stops playback and empties the preview.
    func stop() { stop(saying: nil) }

    private func stop(saying message: String?) {
        moves += 1
        clock?.cancel()
        clock = nil
        left = nil
        failure = message
        phase = .idle
        fillsScreen = false
        programme = nil
        minutesLeft = 0
        #if os(iOS)
        turnsTo = nil
        windowReturnsToFullScreen = false
        #endif
        forgetGuide()
        endMultiview()
        multiviewMemory?.closeLeavers()
        guard let player else { return }
        self.player = nil
        #if os(tvOS)
        // A channel that had already lost its stream can't put the TV back.
        if hasMatchedDisplay, !player.controller.engine.hasCore, let window = player.controller.engine.surface.window {
            player.controller.engine.releaseDisplayMode(in: window)
        }
        hasMatchedDisplay = false
        display = LiveBroadcastDisplayPlan()
        #else
        PictureInPictureCoordinator.shared.endSession(owner: player)
        #endif
        player.close()
    }

    /// The preview's channel belongs to a playlist that has gone.
    var hasLostItsPlaylist: Bool {
        guard phase == .preview, let channel else { return false }
        return !feed.isListed(channel)
    }

    // MARK: What's on

    /// What's on moves with the clock, the guide can arrive after the channel
    /// has started, and a refresh can give the channel another name.
    private func watchClock() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                self.describe()
            }
        }
    }

    /// The viewer renamed a channel, which may be this one.
    func namesChanged() { describe() }

    /// Writes only what changed, so a page isn't redrawn every few seconds.
    private func describe() {
        guard let tuned = channel else { return }
        let channel = feed.current(tuned) ?? tuned
        if channel != tuned { player?.isNow(channel) }
        // The Lock Screen has to be told. Pages read the name themselves.
        let name = channel.shownName()
        if let shownName, shownName != name { player?.publishNowPlaying() }
        shownName = name
        // At the place reached, whichever stream it comes from.
        let now = player?.moment ?? .now
        let current = player?.isInPast == true ? past(channel, at: now) : feed.programme(channel, now) ?? Self.unlisted(channel, at: now)
        if programme != current {
            programme = current
            player?.programme = current
        }
        multiview?.describe()
        let minutes = max(0, Int((current.end.timeIntervalSince(now) / 60).rounded(.up)))
        if minutes != minutesLeft { minutesLeft = minutes }
    }

    /// What a channel has on now, or its name when nothing is known.
    func atLive(_ channel: LiveBroadcast) -> LiveProgramme { feed.programme(channel, .now) ?? Self.unlisted(channel, at: .now) }

    /// What the channel had on at a moment, for a skip that hasn't gone yet.
    func programme(at date: Date) -> LiveProgramme? { channel.map { past($0, at: date) } }

    private func past(_ channel: LiveBroadcast, at date: Date) -> LiveProgramme {
        // Past Programmes has already settled which of two lists to believe,
        // and its programme is the one that was pressed.
        let known = pastProgrammes.flatMap { $0.key == Self.key(channel.id, feed.account(channel)) ? $0.list : nil }?
            .first { $0.start <= date && date < $0.end }
        let listed = known?.title == nil ? feed.programme(channel, date) : nil
        guard listed?.isFiller != false, let known else { return listed ?? Self.unlisted(channel, at: date) }
        return LiveProgramme(
            channelID: channel.id, start: known.start, end: known.end,
            title: LiveTitle(id: "\(channel.id)@\(Int(known.start.timeIntervalSince1970))", kind: .movie, title: known.title ?? channel.name,
                             overview: known.overview, logoURL: channel.logoURL),
            episode: nil, isFiller: known.title == nil
        )
    }

    private static func unlisted(_ channel: LiveBroadcast, at date: Date) -> LiveProgramme {
        let hour = (date.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600
        return LiveProgramme(
            channelID: channel.id, start: Date(timeIntervalSince1970: hour), end: Date(timeIntervalSince1970: hour + 3_600),
            title: LiveTitle(id: channel.id, kind: .movie, title: channel.name, logoURL: channel.logoURL), episode: nil, isFiller: true
        )
    }

    // MARK: Full screen

    /// Opens what's playing full screen, or the pictures of multiview when that's
    /// what was left.
    func expand() {
        // One that's paused, behind or in its past is opened as it is:
        // multiview is always at live.
        if phase == .preview, player?.isBehindOrPaused == false, let channelID, let multiviewMemory, !multiviewMemory.others(beside: channelID, feed: feed).isEmpty {
            return openMultiview(.watching)
        }
        growToFullScreen()
    }

    private func growToFullScreen() {
        guard player != nil, phase == .preview || phase == .returning else { return }
        phase = .expanding
        #if os(iOS)
        turnsTo = PlayerOrientationCoordinator.shared.openingSide
        #endif
        move(toFillScreen: true) { [weak self] in self?.pictureFilledTheScreen() }
    }

    /// The picture has stopped growing. On iPhone the screen turns under it
    /// before the controls open.
    private func pictureFilledTheScreen() {
        #if os(iOS)
        let orientation = PlayerOrientationCoordinator.shared
        guard let side = turnsTo else {
            orientation.activatePlayer()
            return open()
        }
        moves += 1
        let move = moves
        UIView.performWithoutAnimation { orientation.activatePlayer(turningTo: side) }
        Task { [weak self] in
            let turned = await self?.waitForTheScreen { $0.width > $0.height }
            guard let self, self.moves == move, self.phase == .expanding else { return }
            // A screen that wouldn't turn gets its picture upright.
            withAnimation(turned == true ? nil : Self.motion()) { self.turnsTo = nil }
            self.open()
        }
        #else
        open()
        #endif
    }

    private func open() {
        guard player != nil else { return }
        phase = .fullScreen
        #if os(tvOS)
        matchDisplay()
        #endif
    }

    #if os(tvOS)
    /// Matches the TV to the channel, once it's known what that is and the
    /// picture has stopped growing. The viewer's Match Content settings are
    /// the TV's own to apply.
    private func matchDisplay() {
        // Under the guide the viewer may go through several channels, and a TV
        // that changes its mode goes black. Nor while the picture is moving.
        guard let player, player.hasPicture, !showsGuide, !isGuideMoving, multiview == nil || multiview?.stage == .fullScreen else { return }
        let reading = player.reading
        let time = ProcessInfo.processInfo.systemUptime
        guard let mode = display.consider(reading, at: time, isOpen: phase == .fullScreen) else { return }
        displayChange.willAsk()
        let request = VividPlayerDisplayCriteria.Request(
            profile: reading.dolbyVisionProfile, level: reading.dolbyVisionLevel, compatibility: nil, rate: mode.rate,
            width: Int32(clamping: reading.width), height: Int32(clamping: reading.height), signalPeak: reading.peak ?? 0,
            transfer: reading.transfer, primaries: reading.primaries, matrix: reading.matrix)
        let wasAsked = VividPlayerDisplayCriteria.commit(VividPlayerDisplayCriteria.mappingProfile7(request), matchContentEnabled: true,
                                                         window: player.controller.engine.surface.window)
        display.answered(mode, wasAsked: wasAsked, at: time)
        if wasAsked { hasMatchedDisplay = true } else { displayChange.cancel() }
    }
    #endif

    /// Closes full screen. The channel plays on in the preview, unless it had
    /// already given up.
    func returnToPreview() {
        guard phase == .fullScreen || phase == .expanding, let player else { return }
        let failure = player.failure
        multiview?.soundFollowsTheLargeOne()
        phase = .returning
        moves += 1
        let move = moves
        #if os(iOS)
        let orientation = PlayerOrientationCoordinator.shared
        if let side = orientation.sideToStandUpFrom { turnsTo = side }
        orientation.deactivatePlayer()
        #endif
        if let failure { return stop(saying: failure) }
        Task { [weak self] in
            #if os(tvOS)
            let isSeen = await self?.restDisplay(of: player) ?? true
            #else
            await self?.waitForThePage()
            let isSeen = true
            #endif
            guard let self, self.moves == move, self.phase == .returning else { return }
            self.move(toFillScreen: false, animated: isSeen, along: {
                self.forgetGuide()
                self.endMultiview()
            }) { [weak self] in
                self?.phase = .preview
                #if os(iOS)
                self?.turnsTo = nil
                #endif
            }
        }
    }

    #if os(tvOS)
    /// Returns the TV to 60 Hz with the channel's range kept, before the
    /// picture shrinks. False while the TV is black, when moving it would only
    /// be missed.
    private func restDisplay(of player: LiveBroadcastPlayer) async -> Bool {
        display.rested()
        displayChange.willAsk()
        guard player.controller.engine.returnRefreshRate(to: 60) else {
            displayChange.cancel()
            return await displayChange.ends(within: .milliseconds(300))
        }
        guard await displayChange.begins(within: .milliseconds(400)) else { return true }
        return await displayChange.ends(within: .milliseconds(300))
    }
    #endif

    /// The same curve and times as Vivid's own channels.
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
    private func move(toFillScreen fills: Bool, animated: Bool = true, along: () -> Void = {}, finished: @escaping @MainActor () -> Void) {
        move(animated: animated && fills != fillsScreen, {
            fillsScreen = fills
            along()
        }, finished: finished)
    }

    private func move(animated: Bool, _ change: () -> Void, finished: @escaping @MainActor () -> Void) {
        moves += 1
        let move = moves
        let done: @MainActor () -> Void = { [weak self] in
            guard let self, self.moves == move else { return }
            self.moves += 1
            finished()
        }
        guard animated, let motion = Self.motion() else {
            change()
            return done()
        }
        withAnimation(motion) {
            change()
        } completion: {
            done()
        }
        Task { [weak self] in self?.afterwards &+= 1 }
        // SwiftUI may drop a completion when the page goes at the same moment.
        Task {
            try? await Task.sleep(for: .seconds(1))
            done()
        }
    }

    #if os(iOS)
    /// The page has to stand still before the picture shrinks into it. A
    /// screen on its side stands up first, with the picture still over it.
    private func waitForThePage() async {
        if turnsTo != nil { _ = await waitForTheScreen { $0.height > $0.width } }
        try? await Task.sleep(for: .milliseconds(50))
    }

    private func waitForTheScreen(_ isReady: (CGSize) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(700))
        while !isReady(screen) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return true
    }
    #endif

    #if os(iOS)
    // MARK: Picture in Picture

    /// The window's button at full screen: the page comes back under it.
    func leaveForWindow() {
        windowReturnsToFullScreen = true
        returnToPreview()
    }

    /// Back from the window to where the channel was. One that left by itself,
    /// as the app did, is still there. False when nothing is on any more.
    func returnFromWindow() -> Bool {
        if windowReturnsToFullScreen { growToFullScreen() }
        windowReturnsToFullScreen = false
        return player != nil
    }

    /// The window was closed, or never opened. Over the page the preview
    /// carries on. With Vivid away there's no preview to carry on in, and at
    /// full screen the viewer's Background Playback decides, as if they had
    /// left now. A channel they hadn't paused is back when they are.
    func windowClosed(inBackground: Bool) {
        windowReturnsToFullScreen = false
        guard inBackground else { return }
        leftApp()
        switch phase {
        case .preview, .returning: stop()
        case .expanding, .fullScreen: player?.pauseWhileAway()
        case .idle: break
        }
    }
    #endif

    // MARK: Leaving the app

    /// Vivid went to the background, or Apple TV to sleep. The preview belongs
    /// to a page nobody can see, so its channel stops. At full screen it plays
    /// on if the viewer's settings say so. One that was paused stays paused,
    /// without what it held.
    func leftApp() {
        multiview?.leftApp()
        multiviewMemory?.closeLeavers()
        defer { finishClosing() }
        guard let player else { return }
        #if os(iOS)
        let isInWindow = PictureInPictureCoordinator.shared.ownsEngagedSession(player) || player.controller.engine.pictureInPictureActive
        #else
        let isInWindow = false
        #endif
        if !isInWindow { player.leftTheScreen() }
        guard let channel, !player.isPaused, !player.isPausedOnPurpose, player.failure == nil else {
            if !isInWindow { player.letGoWhileAway() }
            return
        }
        // A picture on its way counts as where it's going.
        let isFullScreen = phase == .fullScreen || phase == .expanding
        let left = Left(channel: channel, account: feed.account(channel), isFullScreen: isFullScreen, at: .now, played: player.played,
                        moment: player.moment, wentBack: player.wentBack)
        if !isFullScreen {
            guard !isInWindow else { return }
            stop()
        }
        #if os(iOS)
        // The engine pauses what it has loaded. A channel that's still opening
        // isn't loaded, and would start playing when nobody can see it.
        if isFullScreen, !player.hasPicture, !isInWindow { player.pauseWhileAway() }
        #endif
        if isFullScreen, !isInWindow, !player.playsWhileAway { player.letGoWhileAway() }
        self.left = left
    }

    /// The system stops Vivid soon after it's left, and a stream that's still
    /// closing then stays open at the service, which goes on counting it.
    private func finishClosing() {
        let app = UIApplication.shared
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            app.endBackgroundTask(id)
            id = .invalid
        }
        id = app.beginBackgroundTask(withName: "Vivid live TV closing") { end() }
        Task {
            await VividMPVPlayer.retiredStreamsClosed(within: patience.closing)
            end()
        }
    }

    /// Back where it had got to, or at live.
    func returnedToApp() {
        defer {
            player?.cameBack()
            multiview?.cameBack()
        }
        guard let left else { return }
        self.left = nil
        if left.isFullScreen {
            guard phase == .fullScreen || phase == .expanding, let player, player.channel?.id == left.channel.id else { return }
            return player.returned(after: Date.now.timeIntervalSince(left.at), listened: player.played - left.played)
        }
        // Who's watching is asked first, and may change whose Live this is.
        // The playlist can have been signed in to another account meanwhile.
        guard phase == .idle, !asksWhoIsWatching(), own().phase == .idle, feed.account(left.channel) == left.account else { return }
        tune(to: left.channel, startOrigin: .automatic, from: left.moment, goesBack: left.wentBack)
    }
}

// MARK: - The guide in the player

extension LiveBroadcastPlayback {
    /// Whether full screen has the guide. Not beside multiview, where choosing
    /// another channel would close the viewer's pictures: that has channels of
    /// its own.
    var offersGuide: Bool { multiview == nil && player != nil }

    /// The picture moves up, and the channels come in under it.
    func openGuide() {
        guard offersGuide, !showsGuide, phase == .fullScreen, player?.failure == nil else { return }
        #if os(iOS)
        // It has a layout for each way up, as multiview does. The viewer's own
        // lock is back as it closes.
        let orientation = PlayerOrientationCoordinator.shared
        lockUnderGuide = orientation.currentLock.map { ($0, screen) }
        orientation.followDevice()
        #endif
        isGuideMoving = true
        restThenArrange { [weak self] in
            guard let self, self.offersGuide, self.phase == .fullScreen else { return }
            self.showsGuide = true
        }
    }

    /// The picture fills the screen again.
    func closeGuide() {
        // On the way back to the page it goes with the picture, and a move of
        // its own would overtake that one.
        guard showsGuide, phase == .fullScreen else { return }
        isGuideMoving = true
        #if os(iOS)
        // A lock belongs to the screen it was set on, which a fold changes.
        if let (lock, before) = lockUnderGuide, screen == before || screen == CGSize(width: before.height, height: before.width) {
            PlayerOrientationCoordinator.shared.restoreLock(lock)
        }
        lockUnderGuide = nil
        #endif
        arrange { showsGuide = false }
    }

    /// The picture has gone, or is on its way back to the page.
    private func forgetGuide() {
        showsGuide = false
        isGuideMoving = false
        #if os(iOS)
        lockUnderGuide = nil
        #endif
    }
}

// MARK: - Multiview

extension LiveBroadcastPlayback {
    /// Whether the button shows: a playlist's channel is on, and the device
    /// can show more than one. What the playlist allows is said once it's
    /// open.
    var offersMultiview: Bool { LiveMultiview.deviceLimit != nil && player != nil }

    /// The large one is whatever is on, at live, with `channel` beside it
    /// where one was chosen. Otherwise it brings back the last set, while the
    /// channel that's on is one of them, or has the channels up.
    func openMultiview(adding channel: LiveBroadcast? = nil) {
        if let multiview {
            multiview.showChannels()
        } else {
            openMultiview(.choosing, adding: channel)
        }
        if let channel { multiview?.add(channel) }
    }

    /// Back to the Live page: the large one plays on in the preview, and the
    /// others close. What was on is remembered until Vivid closes.
    func leaveMultiview() {
        guard multiview != nil else { return }
        returnToPreview()
    }

    /// Back to the Live page with nothing on and nothing remembered
    /// (blurbery's decision, 2 January 2027).
    func closeMultiview() {
        guard multiview != nil, phase == .fullScreen || phase == .expanding else { return }
        #if os(iOS)
        PlayerOrientationCoordinator.shared.deactivatePlayer()
        #endif
        withAnimation(.easeOut(duration: 0.25)) {
            endMultiview(comesBack: false, stops: true)
            stop()
        }
    }

    /// Back from the ordinary full screen, to the pictures it came from or the
    /// page.
    func leaveFullScreen() {
        if let multiview, phase == .fullScreen { multiview.returnToPictures() } else { returnToPreview() }
    }

    /// One of them has lost its playlist, or the playlist is signed in to
    /// another account, where the same number is another channel. The large one
    /// plays on, as it does at full screen.
    var hasPicturesWithoutPlaylist: Bool { multiview?.tiles.dropFirst().contains(where: hasLostItsPlaylist) ?? false }

    func removePicturesWithoutPlaylist() {
        for tile in multiview?.tiles.dropFirst() ?? [] where hasLostItsPlaylist(tile) { multiview?.remove(tile.id) }
    }

    private func hasLostItsPlaylist(_ tile: LiveMultiviewTile) -> Bool {
        !feed.isListed(tile.channel) || feed.account(tile.channel) != tile.login
    }

    /// From full screen the large picture shrinks inside it, and from the page
    /// it grows straight to its place.
    ///
    /// A channel chosen to go beside it starts a new pair, and the last set
    /// stays away. On Apple TV either opens on the pictures: nothing is left to
    /// choose, and the channels are one press away.
    private func openMultiview(_ wanted: LiveMultiview.Stage, adding channel: LiveBroadcast? = nil) {
        guard offersMultiview, multiview == nil, phase != .idle, phase != .expanding, let player, let on = player.channel else { return }
        let memory = multiviewMemory ?? LiveMultiviewMemory()
        multiviewMemory = memory
        memory.closeLeavers()
        let made = LiveMultiview(playback: self, memory: memory)
        made.seat(player, on: on, with: channel == nil ? memory.others(beside: on.id, feed: feed) : [])
        #if os(tvOS)
        let stage = channel != nil || made.tiles.count > 1 ? .watching : wanted
        #else
        let stage = wanted
        #endif
        made.stage = stage
        player.take(.large(canPause: false))
        #if os(iOS)
        PlayerOrientationCoordinator.shared.followDevice()
        #endif
        if phase == .fullScreen, !restsFirst {
            // In the animation with the rest: nothing has read `made` yet, so a
            // change to it after this would be drawn without one.
            arrange { multiview = made }
        } else if phase == .fullScreen {
            // The same picture in the same place, until it shrinks.
            made.stage = .fullScreen
            multiview = made
            restThenArrange { made.stage = stage }
        } else {
            arrange {
                multiview = made
                phase = .expanding
                fillsScreen = true
                #if os(iOS)
                turnsTo = nil
                #endif
            }
        }
        if !VividPlaybackHold.shared.isHeld { player.joinLive() }
        made.begin()
    }

    /// Everything in multiview moves through here, all of it at once and on the
    /// curve the preview and full screen use. Where a move overtakes another,
    /// the pictures carry on from where they are.
    func arrange(_ change: () -> Void) {
        let isStill = Self.motion() == nil
        move(animated: true, change) { [weak self] in self?.haveArrived() }
        if isStill { multiview?.fade() }
    }

    private func haveArrived() {
        isGuideMoving = false
        if phase == .expanding { phase = .fullScreen }
        multiview?.settle()
        #if os(tvOS)
        matchDisplay()
        #endif
    }

    /// The TV is at a film's rate, which it leaves before the pictures move.
    private var restsFirst: Bool {
        #if os(tvOS)
        display.asked.map { $0.rate < 48 } ?? false
        #else
        false
        #endif
    }

    /// From full screen, where the TV may be in the channel's own mode. Several
    /// channels have several rates, so at 50 or 60 Hz it stays as it is, which
    /// has no black moment. From a film's rate it goes back to 60 first.
    func restThenArrange(_ change: @escaping () -> Void) {
        #if os(tvOS)
        if let player, restsFirst {
            moves += 1
            let move = moves
            Task { [weak self] in
                _ = await self?.restDisplay(of: player)
                guard let self, self.moves == move, self.player === player else { return }
                self.arrange(change)
            }
            return
        }
        #endif
        arrange(change)
    }

    /// The large one is the one everything else goes by.
    func largeChanged() {
        guard let large = multiview?.large, let new = large.player, new !== player else { return }
        if let player { new.takeSleepTimer(from: player) }
        player = new
        account = large.login
        programme = nil
        #if os(tvOS)
        display = LiveBroadcastDisplayPlan()
        #endif
        describe()
        // After a call it may still have been waiting for its turn to start,
        // which only the small ones have.
        if multiview?.isStoppedFromOutside == false { new.joinLive() }
    }

    /// The large one is on its own again. `comesBack` unless the viewer took the
    /// others away.
    func endMultiview(comesBack: Bool = true, stops: Bool = false) {
        guard let multiview else { return }
        if comesBack {
            multiviewMemory?.remember(multiview.tiles, order: multiview.order, viewer: feed.viewer())
        } else {
            multiviewMemory?.forget()
        }
        self.multiview = nil
        multiview.end(stops: stops)
    }
}
