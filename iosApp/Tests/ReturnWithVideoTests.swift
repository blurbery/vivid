#if os(iOS)
import Security
import XCTest
@testable import Vivid

/// Coming back after 15 minutes with a video open on iPhone and iPad: who
/// carries on watching, and that Who's watching then shows as soon as the
/// video closes, with nothing else opening first.
///
/// Every test uses its own store over its own defaults and Keychain service.
@MainActor
final class ReturnWithVideoTests: XCTestCase {
    private let playing = ReturningVideo(isOnScreen: true, isStillPlaying: true)
    private let notPlaying = ReturningVideo(isOnScreen: true, isStillPlaying: false)
    private let playingInWindow = ReturningVideo(isOnScreen: false, isStillPlaying: true)
    private let pausedInWindow = ReturningVideo(isOnScreen: false, isStillPlaying: false)

    // MARK: Returning

    func testAVideoOnAProfileWithoutAPINStaysOpen() throws {
        for video in [playing, notPlaying] {
            let store = try makeStore(pin: false)
            comeBack(to: store, afterMinutes: 16, video: video)
            XCTAssertFalse(store.showsSelector)
            XCTAssertTrue(store.selectorWaitsForVideo, "Who's watching is due, not forgotten")
            XCTAssertTrue(store.selectionIsPending)
        }
    }

    func testAPINWaitsOnlyForAVideoThatIsStillPlaying() throws {
        let watching = try makeStore(pin: true)
        comeBack(to: watching, afterMinutes: 16, video: playing)
        XCTAssertFalse(watching.showsSelector)
        XCTAssertTrue(watching.selectorWaitsForVideo)

        let left = try makeStore(pin: true)
        comeBack(to: left, afterMinutes: 16, video: notPlaying)
        XCTAssertTrue(left.showsSelector)
        XCTAssertFalse(left.selectorWaitsForVideo)
    }

    func testWithNoVideoOrAShortAbsenceNothingChanges() throws {
        for pin in [false, true] {
            let noVideo = try makeStore(pin: pin)
            comeBack(to: noVideo, afterMinutes: 16, video: nil)
            XCTAssertTrue(noVideo.showsSelector)
            XCTAssertTrue(noVideo.showsAnimation)

            for video in [playing, notPlaying, nil] {
                let short = try makeStore(pin: pin)
                comeBack(to: short, afterMinutes: 14, video: video)
                XCTAssertFalse(short.selectionIsPending)
            }
        }
        let alone = try makeStore(pin: false, others: 0)
        comeBack(to: alone, afterMinutes: 16, video: playing)
        XCTAssertFalse(alone.selectionIsPending, "one plain profile is never asked for")
    }

    func testAlwaysAskingStillWaitsForTheVideo() throws {
        let watching = try makeStore(pin: false)
        watching.alwaysAsks = true
        comeBack(to: watching, afterMinutes: 1, video: playing)
        XCTAssertFalse(watching.showsSelector)
        XCTAssertTrue(watching.selectorWaitsForVideo)
        watching.waitedForVideoClosed(continuingInWindow: false)
        XCTAssertTrue(watching.showsSelector)

        let left = try makeStore(pin: true)
        left.alwaysAsks = true
        comeBack(to: left, afterMinutes: 1, video: notPlaying)
        XCTAssertTrue(left.showsSelector, "a PIN doesn't wait for one left paused")

        let window = try makeStore(pin: true)
        window.alwaysAsks = true
        comeBack(to: window, afterMinutes: 1, video: playingInWindow)
        XCTAssertTrue(window.showsSelector)
        XCTAssertTrue(window.selectorKeepsVideo)
        comeBack(to: window, afterMinutes: 1, video: pausedInWindow)
        XCTAssertFalse(window.selectorKeepsVideo, "left paused, it closes on the next return")
    }

    func testAnUnknownActiveProfileIsTreatedAsHavingAPIN() throws {
        let store = try makeStore(pin: false, active: false)
        comeBack(to: store, afterMinutes: 16, video: notPlaying)
        XCTAssertTrue(store.showsSelector)
    }

    func testEveryReturnWhileWaitingChecksAgain() throws {
        let store = try makeStore(pin: true)
        comeBack(to: store, afterMinutes: 16, video: playing)

        // Control Centre isn't leaving.
        store.enteredForeground(video: notPlaying)
        XCTAssertFalse(store.showsSelector)
        comeBack(to: store, afterMinutes: 1, video: playing)
        XCTAssertTrue(store.selectorWaitsForVideo)

        comeBack(to: store, afterMinutes: 1, video: notPlaying)
        XCTAssertTrue(store.showsSelector, "paused on this return, however short")

        let gone = try makeStore(pin: false)
        comeBack(to: gone, afterMinutes: 16, video: playing)
        comeBack(to: gone, afterMinutes: 1, video: nil)
        XCTAssertTrue(gone.showsSelector, "the video went while Vivid was away")
    }

    func testALaunchForgetsTheVideoAndAsks() throws {
        let store = try makeStore(pin: false)
        comeBack(to: store, afterMinutes: 16, video: playing)
        store.prepareColdLaunch()
        XCTAssertTrue(store.showsSelector)
        XCTAssertFalse(store.selectorWaitsForVideo)
    }

    // MARK: Picture in Picture

    func testAWindowAloneNeverLeavesTheAppOpen() throws {
        for pin in [false, true] {
            let store = try makeStore(pin: pin)
            comeBack(to: store, afterMinutes: 16, video: playingInWindow)
            XCTAssertTrue(store.showsSelector)
            XCTAssertTrue(store.selectorKeepsVideo, "its player may come back over Who's watching")
        }
        let paused = try makeStore(pin: true)
        comeBack(to: paused, afterMinutes: 16, video: pausedInWindow)
        XCTAssertTrue(paused.showsSelector)
        XCTAssertFalse(paused.selectorKeepsVideo)

        let stopped = try makeStore(pin: true)
        comeBack(to: stopped, afterMinutes: 16, video: playingInWindow)
        comeBack(to: stopped, afterMinutes: 1, video: pausedInWindow)
        XCTAssertFalse(stopped.selectorKeepsVideo)
    }

    func testAWindowComesBackOverWhosWatchingOnlyWhenAllowed() throws {
        let router = AppRouter()
        let player = try PlayerPolishFixture.make(in: self).model
        defer { PlayerPresentationRestoration.discardAdoption(for: player) }
        router.presentItemDetail(contentId: "page")
        router.presentPlayer(contentId: PlayerPolishFixture.contentId)
        let original = try XCTUnwrap(router.presentedPlayer)
        PlayerPresentationRestoration.recordPresentation(original, from: router)
        router.dismissPlayerPresentation(id: original.id)

        let refused = try makeStore(pin: true)
        comeBack(to: refused, afterMinutes: 16, video: pausedInWindow)
        XCTAssertFalse(PlayerPresentationRestoration.reopen(player, accounts: refused))
        XCTAssertNil(router.presentedPlayer)

        let allowed = try makeStore(pin: true)
        comeBack(to: allowed, afterMinutes: 16, video: playingInWindow)
        XCTAssertTrue(PlayerPresentationRestoration.reopen(player, accounts: allowed))
        let restored = try XCTUnwrap(router.presentedPlayer)
        XCTAssertNil(restored.detailPresentationID, "over Who's watching, not the page it came from")
        XCTAssertEqual(PlayerPresentationRestoration.reopenedID, restored.id)
    }

    // MARK: The open player

    func testClosingThePlayerShowsWhosWatchingAtOnce() throws {
        let store = try makeStore(pin: false)
        let open = OpenPlayer(accounts: { store })
        let player = try PlayerPolishFixture.make(in: self).model
        open.arrived(player)
        comeBack(to: store, afterMinutes: 16, video: try XCTUnwrap(open.returningVideo))
        XCTAssertTrue(store.selectorWaitsForVideo)

        open.left(player)

        XCTAssertTrue(store.showsSelector, "in the same step, before the cover goes")
        XCTAssertFalse(store.selectorWaitsForVideo)
        XCTAssertFalse(store.selectorKeepsVideo)
    }

    func testAnotherPlayerEndsTheWait() throws {
        let store = try makeStore(pin: false)
        let open = OpenPlayer(accounts: { store })
        let first = try PlayerPolishFixture.make(in: self).model
        let second = try PlayerPolishFixture.make(in: self).model
        open.arrived(first)
        comeBack(to: store, afterMinutes: 16, video: notPlaying)
        open.arrived(second)
        XCTAssertTrue(store.showsSelector)
    }

    func testClosingAPlayerNobodyWaitsForAsksNothing() throws {
        let store = try makeStore(pin: true)
        let open = OpenPlayer(accounts: { store })
        let player = try PlayerPolishFixture.make(in: self).model
        open.arrived(player)
        open.left(player)
        XCTAssertFalse(store.selectionIsPending)
    }

    // MARK: A PIN and other titles

    func testAPINLocksWhenItsVideoFailsOrIsInterrupted() throws {
        for pin in [false, true] {
            for inWindow in [false, true] {
                let scene = try makeScene(pin: pin, inWindow: inWindow)
                // The person already watching pauses.
                scene.player.vividPlaybackController.pause()
                XCTAssertFalse(scene.open.heldVideoStopped)
                XCTAssertFalse(scene.player.isDisposed)

                scene.player.error = "failed"
                XCTAssertTrue(scene.open.heldVideoStopped)
                scene.open.heldVideoWasStopped()
                assertLocked(pin, scene)
            }
        }
    }

    /// The window has no cover to take away, so only ending its session stops
    /// it accepting Play or going on to the next episode.
    func testTheEndOfAnEpisodeStartsNoSuccessorForAPIN() throws {
        for pin in [false, true] {
            for inWindow in [false, true] {
                let scene = try makeScene(pin: pin, inWindow: inWindow, position: PlayerPolishFixture.duration)
                scene.player.handleEndOfFile()

                XCTAssertEqual(scene.player.showNextUpScreen, !pin)
                XCTAssertNil(scene.starts.first, "nothing loads by itself at once")
                assertLocked(pin, scene)
                let entries = scene.player.testRecorder?.entries ?? []
                XCTAssertTrue(entries.contains {
                    if case .progressReport(_, let completed) = $0 { return completed == PlayerPolishFixture.contentId }
                    return false
                }, "the finished episode is recorded before the session ends")
            }
        }
    }

    func testAnotherTitleLocksInsteadOfStarting() throws {
        let routes: [@MainActor (PlayerViewModel) -> Void] = [
            { $0.playNextEpisode(startOrigin: .automatic) },
            { $0.playNextEpisodeNow() },
            { $0.prismLoad(contentId: "group-next", fileId: nil, position: nil) },
        ]
        for pin in [false, true] {
            for inWindow in [false, true] {
                for route in routes {
                    let scene = try makeScene(pin: pin, inWindow: inWindow)
                    route(scene.player)
                    XCTAssertEqual(scene.starts.count, pin ? 0 : 1)
                    assertLocked(pin, scene)
                }
            }
        }
    }

    func testReloadingTheSameTitleIsNotAnotherOne() throws {
        let scene = try makeScene(pin: true)
        scene.player.beginFreshLoad(request: try XCTUnwrap(scene.player.lastLoadRequest), progressPosition: nil)
        XCTAssertEqual(scene.starts.count, 1)
        XCTAssertFalse(scene.player.isDisposed)
    }

    func testAQueueChoiceLocksAPIN() throws {
        let scene = try makeScene(pin: true)
        scene.player.playQueuedItem(PlaybackQueueEntry(contentId: "queued", title: "Queued"))
        XCTAssertTrue(scene.starts.isEmpty)
        assertLocked(true, scene)
    }

    /// The episode the viewer came back to plays to its end: Next Up's own
    /// prompt neither opens nor cuts it short. Asking for Next Up locks.
    func testNextUpNeverOpensForAPIN() throws {
        for pin in [false, true] {
            for inWindow in [false, true] {
                let scene = try makeScene(pin: pin, inWindow: inWindow, position: PlayerPolishFixture.duration - 5)
                scene.player.updateNextUpPresentation(for: PlayerPolishFixture.duration - 5)
                XCTAssertEqual(scene.player.showNextUpScreen, !pin)
                XCTAssertFalse(scene.player.isDisposed, "the episode isn't cut short")
            }
        }

        let asked = try makeScene(pin: true)
        asked.player.beginNextUpPostroll(videoEnded: false, source: .hud)
        XCTAssertFalse(asked.player.showNextUpScreen)
        assertLocked(true, asked)
    }

    /// Next Up had opened over the credits before Vivid came back.
    func testComingBackTakesAnOpenPromptAwayAndPlaysOn() throws {
        for pin in [false, true] {
            let scene = try makeScene(pin: pin, position: PlayerPolishFixture.duration - 60, due: false)
            let player = scene.player
            player.beginNextUpPostroll(videoEnded: false, source: .credits)
            XCTAssertTrue(player.showNextUpScreen)
            XCTAssertNotNil(player.nextUpCountdownTask)

            noteAway(scene.store, minutes: 16)
            scene.open.cameToForeground()

            assertLocked(false, scene)
            XCTAssertEqual(player.showNextUpScreen, !pin)
            XCTAssertEqual(player.nextUpCountdownTask == nil, pin, "no count is left to start the next episode")
            XCTAssertEqual(player.nextUpCountdownSeconds == nil, pin)
            XCTAssertTrue(scene.starts.isEmpty)

            guard pin else { continue }
            player.currentTime = PlayerPolishFixture.duration
            player.handleEndOfFile()
            assertLocked(true, scene)
            XCTAssertTrue(scene.starts.isEmpty)
        }

        let ended = try makeScene(pin: true, position: PlayerPolishFixture.duration, due: false)
        ended.player.handleEndOfFile()
        XCTAssertTrue(ended.player.showNextUpScreen)
        noteAway(ended.store, minutes: 16)
        ended.open.cameToForeground()
        assertLocked(true, ended)
    }

    /// A PIN can be read from the Keychain, so time ticks don't ask for it.
    func testTimeTicksDoNotAskForThePIN() throws {
        let scene = try makeScene(pin: true)
        var asked = 0
        let store = scene.store
        let open = OpenPlayer(accounts: { asked += 1; return store })
        open.arrived(scene.player)
        scene.player.openPlayer = open

        asked = 0
        for tick in 0..<5 { scene.player.updateNextUpPresentation(for: 1_200 + Double(tick)) }
        XCTAssertEqual(asked, 0, "no prompt is near")

        let nearEnd = PlayerPolishFixture.duration - 5
        scene.player.currentTime = nearEnd
        scene.player.updateNextUpPresentation(for: nearEnd)
        let once = asked
        XCTAssertGreaterThan(once, 0)
        for tick in 1..<4 { scene.player.updateNextUpPresentation(for: nearEnd + Double(tick)) }
        XCTAssertEqual(asked, once, "the prompt stays away without asking again")
        XCTAssertFalse(scene.player.showNextUpScreen)
        assertLocked(false, scene)

        scene.player.playNextEpisodeNow()
        assertLocked(true, scene)
    }

    func testNothingLocksWhenNothingIsDue() throws {
        let scene = try makeScene(pin: true, due: false)
        XCTAssertFalse(scene.player.locksInsteadOfAnotherTitle())
        scene.open.heldVideoWasStopped()
        XCTAssertFalse(scene.player.isDisposed)
        XCTAssertFalse(scene.store.selectionIsPending)
    }

    // MARK: Coming back through the player

    func testComingBackEndsAVideoAPINRefuses() throws {
        for inWindow in [false, true] {
            for pin in [false, true] {
                let scene = try makeScene(pin: pin, inWindow: inWindow, due: false)
                scene.player.vividPlaybackController.pause()
                scene.player.vividEngine.debugSetState(.paused)
                noteAway(scene.store, minutes: 16)
                scene.open.cameToForeground()
                XCTAssertEqual(scene.player.isDisposed, pin, "a paused window can't accept Play again")
                XCTAssertEqual(scene.store.showsSelector, pin || inWindow)
                XCTAssertEqual(scene.open.panelCloses, 0)
            }
        }
    }

    func testPanelsCloseOnlyForAPIN() throws {
        for pin in [false, true] {
            let scene = try makeScene(pin: pin, due: false)
            noteAway(scene.store, minutes: 16)
            scene.open.cameToForeground()
            XCTAssertTrue(scene.store.selectorWaitsForVideo)
            XCTAssertEqual(scene.open.panelCloses, pin ? 1 : 0)
            // Control Centre isn't a return.
            scene.open.cameToForeground()
            XCTAssertEqual(scene.open.panelCloses, pin ? 1 : 0)
        }
    }

    func testAPINFromICloudJudgesTheOpenVideoAgain() throws {
        for playing in [false, true] {
            let scene = try makeScene(pin: false)
            if !playing {
                scene.player.vividPlaybackController.pause()
                scene.player.vividEngine.debugSetState(.paused)
            }
            let before = scene.open.heldVideoHasPIN
            XCTAssertEqual(before, false)
            XCTAssertTrue(scene.keychain.set("{}", for: SharedStorage.savedProfilePINAccount(for: "profile-0")))
            XCTAssertEqual(scene.open.heldVideoHasPIN, true)
            scene.open.heldVideoPINChanged(from: before, to: true)
            assertLocked(!playing, scene)
            XCTAssertEqual(scene.open.panelCloses, playing ? 1 : 0)
        }
    }

    // MARK: Still playing

    func testARebufferOrASeekIsStillPlaying() throws {
        let player = try makePlayingModel()
        XCTAssertTrue(player.isStillPlaying)
        player.isBuffering = true
        player.isLoading = true
        XCTAssertTrue(player.isStillPlaying, "a rebuffer")
        player.isBuffering = false
        player.isLoading = false
        player.isScrubbing = true
        XCTAssertTrue(player.isStillPlaying, "a scrub")
    }

    /// The engine's own transitions: a seek that lands before the cache has
    /// filled leaves its state at seeking.
    func testASeekLandingWhileBufferingIsStillPlaying() throws {
        let player = try makePlayingModel()
        let engine = player.vividEngine
        engine.debugReceiveEvent("file-loaded")
        engine.play()
        engine.debugReceiveEvent("playback-restart")
        XCTAssertTrue(player.isStillPlaying)

        engine.debugReceiveProperty("seeking", value: true)
        XCTAssertTrue(player.isStillPlaying)
        engine.debugReceiveProperty("paused-for-cache", value: true)
        engine.debugReceiveProperty("seeking", value: false)
        XCTAssertEqual(engine.state, .seeking)
        XCTAssertFalse(engine.isSeeking)
        XCTAssertTrue(player.isStillPlaying)

        // Paused while it still buffers.
        engine.debugReceiveProperty("pause", value: true)
        XCTAssertFalse(player.isStillPlaying)
    }

    func testAnythingInDoubtIsNotStillPlaying() throws {
        let doubts: [(String, @MainActor (PlayerViewModel) -> Void)] = [
            ("paused by the viewer", { $0.vividPlaybackController.pause() }),
            ("engine paused alone", { $0.vividEngine.debugSetState(.paused) }),
            ("not started", { $0.startedVividLoadEpoch = nil }),
            ("still opening", { $0.establishedVividLoadEpoch = nil }),
            ("being replaced", { $0.freshLoadOwnsFailureHandling = true }),
            ("ended", { $0.hasReachedEndOfFile = true }),
            ("failed", { $0.error = "failed" }),
            ("Next Up after the end", { $0.nextUpScreenVideoEnded = true }),
            ("held", { _ in VividPlaybackHold.shared.holdUntilPlay() }),
        ]
        defer { VividPlaybackHold.shared.resetForTesting() }
        for (what, change) in doubts {
            let player = try makePlayingModel()
            change(player)
            XCTAssertFalse(player.isStillPlaying, what)
            player.freshLoadOwnsFailureHandling = false
        }
    }

    // MARK: Prism

    func testAWaitingInvitationOutlivesThePlayer() throws {
        let center = PrismCenter.shared
        defer { center.debugJoining(waitsForLibrary: false, player: nil) }
        for waits in [false, true] {
            let player = try PlayerPolishFixture.make(in: self).model
            center.debugJoining(waitsForLibrary: waits, player: player)
            center.playerClosed(player)
            XCTAssertEqual(center.phase, waits ? .joining : .idle, "it waits for a profile to be chosen")
        }
    }

    /// End of Episode tells Prism before the lock ends the session.
    func testAWaitingInvitationOutlivesTheSleepTimer() throws {
        let center = PrismCenter.shared
        defer { center.debugJoining(waitsForLibrary: false, player: nil) }
        for waits in [false, true] {
            let scene = try makeScene(pin: true, position: PlayerPolishFixture.duration)
            scene.player.setSleepTimer(.endOfEpisode)
            center.debugJoining(waitsForLibrary: waits, player: scene.player)
            scene.player.handleEndOfFile()
            assertLocked(true, scene)
            XCTAssertEqual(center.phase, waits ? .joining : .idle)
        }
    }

    // MARK: Links

    func testLinksWaitWhileWhosWatchingIsDue() throws {
        let store = try makeStore(pin: false)
        let open = OpenPlayer(accounts: { store })
        XCTAssertFalse(open.linksWait)
        noteAway(store, minutes: 14)
        XCTAssertFalse(open.linksWait, "nobody will be asked for")
        noteAway(store, minutes: 16)
        XCTAssertTrue(open.linksWait, "with no video open either, choosing a profile would close what it opened")
        let player = try PlayerPolishFixture.make(in: self).model
        open.arrived(player)
        noteAway(store, minutes: 16)
        XCTAssertTrue(open.linksWait, "it arrived before the time away was looked at")
        comeBack(to: store, afterMinutes: 16, video: notPlaying)
        XCTAssertTrue(open.linksWait)

        let model = AppRootModel()
        model.router.authState = .authenticated
        model.returnLocked = { false }
        model.selectingAccount = { open.linksWait }
        model.selectedAccount = { "owner" }
        for link in ["vivid://play/movie", "vivid://item/movie", "vivid://downloads", "vivid://search?q=film"] {
            let url = try XCTUnwrap(URL(string: link))
            model.handleDeepLink(url)
            XCTAssertEqual(model.pendingDeepLink, url)
            XCTAssertEqual(model.pendingDeepLinkAccountID, "owner")
            XCTAssertNil(model.router.presentedPlayer)
            XCTAssertNil(model.router.presentedItemDetail)
            XCTAssertNil(model.router.requestedSearch)
            XCTAssertNil(model.router.requestedTab)
        }

        store.showsSelector = false
        open.left(player)
        XCTAssertFalse(open.linksWait, "a profile was chosen")
    }

    func testAPlayLinkNeverStopsAVideoPlayingOverSearch() async throws {
        let scene = try makeScene(pin: false, due: false)
        XCTAssertTrue(scene.player.isStillPlaying)
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        model.openPlayer = scene.open
        let search = AppRouter()
        search.appRouter = model.router
        search.presentPlayer(contentId: "playing")
        model.router.searchRouter = search
        model.router.isSearchPageOpen = true

        let url = try XCTUnwrap(URL(string: "vivid://play/movie"))
        model.handleDeepLink(url)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.pendingDeepLink, url)
        XCTAssertEqual(search.presentedPlayer?.contentId, "playing")
        XCTAssertNil(model.router.presentedPlayer)
    }

    // MARK: Fixture

    /// A playing episode with another after it, open as Vivid came back.
    private final class Scene {
        let store: TVSavedAccountStore
        let open: OpenPlayer
        let player: PlayerViewModel
        let keychain: SharedKeychain
        var starts: [String] = []

        init(store: TVSavedAccountStore, open: OpenPlayer, player: PlayerViewModel, keychain: SharedKeychain) {
            self.store = store
            self.open = open
            self.player = player
            self.keychain = keychain
        }
    }

    private func makePlayingModel(position: Double = 1_200) throws -> PlayerViewModel {
        VividPlaybackHold.shared.resetForTesting()
        let player = try PlayerPolishFixture.make(in: self, position: position).model
        player.vividEngine.debugSetState(.playing)
        return player
    }

    private func makeScene(pin: Bool, inWindow: Bool = false, position: Double = 1_200, due: Bool = true) throws -> Scene {
        let store = try makeStore(pin: pin)
        let player = try makePlayingModel(position: position)
        let open = OpenPlayer(accounts: { store }, window: { [weak player] in inWindow ? player : nil })
        player.openPlayer = open
        player.isPlayerPresentationVisible = !inWindow
        if !inWindow { open.arrived(player) }
        let scene = Scene(store: store, open: open, player: player,
                          keychain: try XCTUnwrap(keychains[ObjectIdentifier(store)]))
        player.debugFreshLoadInterceptor = { [weak scene] request, _ in
            scene?.starts.append(request.contentId)
            return true
        }
        if due {
            comeBack(to: store, afterMinutes: 16, video: inWindow ? playingInWindow : playing)
            XCTAssertTrue(inWindow ? store.selectorKeepsVideo : store.selectorWaitsForVideo)
        }
        return scene
    }

    /// Locked: the session has ended and only Who's watching is left.
    private func assertLocked(_ locked: Bool, _ scene: Scene, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(scene.player.isDisposed, locked, file: file, line: line)
        if locked {
            XCTAssertTrue(scene.store.showsSelector, file: file, line: line)
            XCTAssertFalse(scene.store.selectorKeepsVideo, file: file, line: line)
        } else {
            XCTAssertTrue(scene.store.selectorWaitsForVideo || scene.store.selectorKeepsVideo, file: file, line: line)
        }
    }

    private static let backgroundedAtKey = "vivid.accounts.backgroundedAt"
    private var defaults: [ObjectIdentifier: SharedDefaults] = [:]
    private var keychains: [ObjectIdentifier: SharedKeychain] = [:]

    private func noteAway(_ store: TVSavedAccountStore, minutes: Double) {
        defaults[ObjectIdentifier(store)]?.set(String(Date().timeIntervalSince1970 - minutes * 60),
                                               forKey: Self.backgroundedAtKey)
    }

    private func comeBack(to store: TVSavedAccountStore, afterMinutes minutes: Double, video: ReturningVideo?) {
        noteAway(store, minutes: minutes)
        store.enteredForeground(video: video)
        XCTAssertNil(defaults[ObjectIdentifier(store)]?.string(forKey: Self.backgroundedAtKey),
                     "the time away is used once")
    }

    private func makeStore(pin: Bool, others: Int = 1, active: Bool = true) throws -> TVSavedAccountStore {
        let suiteName = "return-with-video-tests.shared.\(UUID().uuidString)"
        let standardName = "return-with-video-tests.standard.\(UUID().uuidString)"
        let service = "return-with-video-tests.\(UUID().uuidString)"
        let shared = SharedDefaults(suite: try XCTUnwrap(UserDefaults(suiteName: suiteName)),
                                    standard: try XCTUnwrap(UserDefaults(suiteName: standardName)))
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: suiteName)
            UserDefaults().removePersistentDomain(forName: standardName)
            SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service] as CFDictionary)
        }
        let accounts = (0...others).map { index in
            TVSavedAccount(id: "profile-\(index)", serverID: "server", userID: "\(index)", username: "viewer",
                           profile: nil, requiresLogin: false, pinEnabled: index == 0 && pin)
        }
        shared.set(try JSONEncoder().encode(accounts), forKey: SharedStorage.savedAccountsKey)
        shared.set(try JSONEncoder().encode(Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, Date()) })),
                   forKey: "vivid.accountModificationDates.v1")
        if active { shared.set("profile-0", forKey: SharedStorage.activeSavedAccountKey) }
        var collaborators = TVSavedAccountStore.Collaborators.live
        collaborators.resetLaunchBehavior = {}
        let keychain = SharedKeychain(service: service, accessGroup: nil, usesUserIndependentKeychain: false,
                                      allowsAppLocalFallback: false)
        let store = TVSavedAccountStore(defaults: shared, keychain: keychain, collaborators: collaborators)
        keychains[ObjectIdentifier(store)] = keychain
        defaults[ObjectIdentifier(store)] = shared
        return store
    }
}
#endif
