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

        // Pressing Play in the window later doesn't earn it a way back.
        comeBack(to: paused, afterMinutes: 16, video: playingInWindow)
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

    func testAPINStopsWaitingWhenItsVideoEndsFailsOrChanges() throws {
        let endings: [@MainActor (PlayerViewModel) -> Void] = [
            { $0.hasReachedEndOfFile = true },
            { $0.error = "failed" },
        ]
        for pin in [false, true] {
            for end in endings {
                let store = try makeStore(pin: pin)
                let open = OpenPlayer(accounts: { store })
                let player = try PlayerPolishFixture.make(in: self).model
                open.arrived(player)
                comeBack(to: store, afterMinutes: 16, video: playing)
                let before = try XCTUnwrap(open.heldVideo)

                // The person already watching pauses.
                player.isPlaying = false
                XCTAssertEqual(open.heldVideo, before)

                end(player)
                open.heldVideoChanged(from: before, to: open.heldVideo)
                XCTAssertEqual(store.showsSelector, pin)
            }
            let store = try makeStore(pin: pin)
            let open = OpenPlayer(accounts: { store })
            let player = try PlayerPolishFixture.make(in: self).model
            open.arrived(player)
            comeBack(to: store, afterMinutes: 16, video: playing)
            let now = try XCTUnwrap(open.heldVideo)
            let next = OpenPlayer.HeldVideo(player: now.player, contentID: "next", hasStopped: false)
            open.heldVideoChanged(from: now, to: next)
            XCTAssertEqual(store.showsSelector, pin, "Next Up is another video")
        }
    }

    func testAnInterruptionLocksAPIN() throws {
        for pin in [false, true] {
            let store = try makeStore(pin: pin)
            let open = OpenPlayer(accounts: { store })
            let player = try PlayerPolishFixture.make(in: self).model
            open.playbackHoldBegan()
            open.arrived(player)
            open.playbackHoldBegan()
            XCTAssertFalse(store.selectionIsPending, "nothing is due")
            comeBack(to: store, afterMinutes: 16, video: playing)
            open.playbackHoldBegan()
            XCTAssertEqual(store.showsSelector, pin)
        }
    }

    func testDoubtfulPlaybackIsNotCertainlyPlaying() throws {
        let player = try PlayerPolishFixture.make(in: self).model
        // The view model still says playing, but its engine isn't.
        player.isPlaying = true
        XCTAssertTrue(player.vividPlaybackController.isPaused)
        XCTAssertFalse(player.isCertainlyPlaying)
    }

    // MARK: Links

    func testLinksWaitWhileWhosWatchingIsDue() throws {
        let store = try makeStore(pin: false)
        let open = OpenPlayer(accounts: { store })
        XCTAssertFalse(open.linksWait)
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

    // MARK: Fixture

    private static let backgroundedAtKey = "vivid.accounts.backgroundedAt"
    private var defaults: [ObjectIdentifier: SharedDefaults] = [:]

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
        let store = TVSavedAccountStore(
            defaults: shared,
            keychain: SharedKeychain(service: service, accessGroup: nil, usesUserIndependentKeychain: false,
                                     allowsAppLocalFallback: false),
            collaborators: collaborators
        )
        defaults[ObjectIdentifier(store)] = shared
        return store
    }
}
#endif
