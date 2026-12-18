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
        player.prismLoad(contentId: id, fileId: 43, position: 30)
        XCTAssertEqual(player.lastLoadRequest?.movieLimit, limit)
        XCTAssertEqual(player.lastLoadRequest?.preferredFileId, 43)
        player.prismLoad(contentId: PlayerPolishFixture.nextContentId, fileId: nil, position: nil)
        XCTAssertEqual(player.lastLoadRequest?.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertNil(player.lastLoadRequest?.movieLimit)
        XCTAssertTrue(player.canSwitchPrismVersion(for: PlayerPolishFixture.nextContentId))
    }

    #if os(iOS)
    func testPiPRestoreBelongsOnlyToItsOwnPresentation() throws {
        let router = AppRouter()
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
        XCTAssertTrue(PlayerPresentationRestoration.reopen(player))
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
        XCTAssertTrue(PlayerPresentationRestoration.reopen(active))
        let restored = try XCTUnwrap(router.presentedPlayer)
        XCTAssertEqual(restored.movieLimit, limit)
        XCTAssertEqual(restored.fileId, 42)
        XCTAssertNil(PlayerPresentationRestoration.consumeAdoption(presentationID: replacement.id))
        XCTAssertTrue(PlayerPresentationRestoration.consumeAdoption(presentationID: restored.id) === active)
    }
    #endif
}
