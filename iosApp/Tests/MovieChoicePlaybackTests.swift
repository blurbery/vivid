import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class MovieChoicePlaybackTests: XCTestCase {
    func testPrismKeepsLimitOnlyForTheSameTitle() throws {
        let player = try PlayerPolishFixture.make(in: self).model
        let id = PlayerPolishFixture.contentId
        let limit = MoviePlaybackLimit(contentId: id, fileId: 42, minutes: 90)
        XCTAssertTrue(player.canSwitchPrismVersion(for: id))
        player.lastLoadRequest?.movieLimit = limit
        XCTAssertFalse(player.canSwitchPrismVersion(for: id))
        let epoch = player.activeVividLoadEpoch
        player.prismLoad(contentId: id, fileId: 43, position: 30)
        XCTAssertEqual(player.activeVividLoadEpoch, epoch)
        XCTAssertEqual(player.lastLoadRequest?.preferredFileId, 42)
        XCTAssertTrue(player.acceptsPrismFile(contentId: id, fileId: 42))
        XCTAssertTrue(player.acceptsPrismFile(contentId: id, fileId: nil))
        player.prismLoad(contentId: id, fileId: 42, position: 30)
        XCTAssertEqual(player.lastLoadRequest?.movieLimit, limit)
        XCTAssertEqual(player.lastLoadRequest?.preferredFileId, 42)
        player.prismLoad(contentId: PlayerPolishFixture.nextContentId, fileId: nil, position: nil)
        XCTAssertEqual(player.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertNil(player.lastLoadRequest?.movieLimit)
        XCTAssertTrue(player.canSwitchPrismVersion(for: PlayerPolishFixture.nextContentId))
    }

    func testRefusedChangeRequiresTheOriginalLiveStream() throws {
        let fixture = try PlayerPolishFixture.make(in: self)
        let player = fixture.model
        let session = try XCTUnwrap(player.activePlaybackSessionId)
        let plan = PlaybackEndFixtures.plan(sessionId: session, durationSeconds: PlayerPolishFixture.duration)
        player.activePreparedProtocolV3 = PreparedPlaybackV3(
            playbackAttemptId: "play", planAttemptId: "plan", planAttemptKey: plan.planAttemptKey,
            outputContextId: nil, serverFeatures: [], plan: plan
        )
        let refusal = PlaybackSessionBridge.RefusedPickerChange(
            sessionID: session, stamp: .init(playback: "play", plan: "plan", key: plan.planAttemptKey),
            limit: MoviePlaybackLimit(contentId: PlayerPolishFixture.contentId, fileId: 42, minutes: 90)
        )
        func canKeep(_ state: PlaybackState, failure: PlaybackErrorInfo? = nil) -> Bool {
            player.canKeepPickerStream(refusal, epoch: fixture.epoch, state: state, failure: failure)
        }
        XCTAssertTrue(canKeep(.paused))
        let failure = PlaybackErrorInfo(kind: .softwarePipelineFailed, message: "Decoder stopped")
        XCTAssertFalse(canKeep(.paused, failure: failure))
        XCTAssertFalse(canKeep(.error("Decoder stopped")))
        XCTAssertFalse(canKeep(.ended))
        XCTAssertFalse(canKeep(.idle))
        XCTAssertTrue(canKeep(.playing))
        player.activePlaybackSessionId = "replacement"
        XCTAssertFalse(canKeep(.playing))
        player.activePlaybackSessionId = session
        player.startedVividLoadEpoch = nil
        XCTAssertFalse(canKeep(.playing))
        player.startedVividLoadEpoch = fixture.epoch
        player.hasReachedEndOfFile = true
        XCTAssertFalse(canKeep(.playing))
    }

    func testOnlySeparateOptionalReplansCanKeepTheLiveStream() {
        for operation in ["quality_change", "track_change"] {
            XCTAssertTrue(PlaybackSessionBridge.canRefusePickerChange(operation: operation, live: "a", replacement: "b"))
            XCTAssertFalse(PlaybackSessionBridge.canRefusePickerChange(operation: operation, live: "a", replacement: "a"))
        }
        for operation in ["failure_recovery", "seek_reanchor", "output_change"] {
            XCTAssertFalse(PlaybackSessionBridge.canRefusePickerChange(operation: operation, live: "a", replacement: "b"))
        }
    }

    #if os(iOS)
    func testPiPRestoreBelongsOnlyToItsOwnPresentation() throws {
        let router = AppRouter()
        // The app's own store can be on Who's watching, which refuses a
        // restore, when the simulator is signed in.
        let suite = "movie-choice-playback-tests.\(UUID().uuidString)"
        let emptyDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let accounts = TVSavedAccountStore(
            defaults: SharedDefaults(suite: emptyDefaults, standard: emptyDefaults),
            keychain: SharedKeychain(service: suite, accessGroup: nil, usesUserIndependentKeychain: false,
                                     allowsAppLocalFallback: false)
        )
        XCTAssertFalse(accounts.showsSelector)
        let player = try PlayerPolishFixture.make(in: self).model
        let id = PlayerPolishFixture.contentId
        let limit = MoviePlaybackLimit(contentId: id, fileId: 42, minutes: 90)
        PlayerPresentationRestoration.rootSiteAdded(ObjectIdentifier(router))
        defer {
            PlayerPresentationRestoration.discardAdoption(for: player)
            PlayerPresentationRestoration.rootSiteRemoved(ObjectIdentifier(router))
        }
        router.presentPlayer(contentId: id, fileId: 43)
        let original = try XCTUnwrap(router.presentedPlayer)
        PlayerPresentationRestoration.recordPresentation(original, from: router)
        router.dismissPlayerPresentation(id: original.id)
        XCTAssertTrue(PlayerPresentationRestoration.reopen(player, accounts: accounts))
        let staged = try XCTUnwrap(router.presentedPlayer)
        router.presentPlayer(contentId: id, fileId: 42, movieLimit: limit)
        let replacement = try XCTUnwrap(router.presentedPlayer)
        XCTAssertNil(PlayerPresentationRestoration.consumeAdoption(presentationID: replacement.id))
        XCTAssertNil(PlayerPresentationRestoration.consumeAdoption(presentationID: staged.id))

        XCTAssertTrue(player.isDisposed)
        let active = try PlayerPolishFixture.make(in: self).model
        defer { PlayerPresentationRestoration.discardAdoption(for: active) }
        PlayerPresentationRestoration.recordPresentation(replacement, from: router)
        router.dismissPlayerPresentation(id: replacement.id)
        XCTAssertTrue(PlayerPresentationRestoration.reopen(active, accounts: accounts))
        let restored = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(restored.movieLimit, limit)
        XCTAssertEqual(restored.fileId, 42)
        XCTAssertNil(PlayerPresentationRestoration.consumeAdoption(presentationID: replacement.id))
        XCTAssertTrue(PlayerPresentationRestoration.consumeAdoption(presentationID: restored.id) === active)
    }
    #endif
}
