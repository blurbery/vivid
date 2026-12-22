// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Preparing the next episode's start while Next Up shows: when what was
/// prepared may be used, what drops it, and what the player asks to have
/// prepared.
@MainActor
final class PlaybackStartPreparationTests: XCTestCase {
    private typealias Preparation = PlaybackStartPreparation

    private func stamp(
        contentId: String = "episode-2",
        provider: MediaServerProvider = .jellyfin,
        profileId: String? = "profile-1",
        serverAddress: String? = "https://media.example.test",
        networkGeneration: Int = 4
    ) -> Preparation.Stamp {
        Preparation.Stamp(contentId: contentId, provider: provider, profileId: profileId,
                          serverAddress: serverAddress, networkGeneration: networkGeneration)
    }

    private func key(
        fileId: Int = 42, startPosition: Double = 0, audioOrdinal: Int? = 1, subtitleIndex: Int? = nil,
        burnInSubtitleIndex: Int? = nil, quality: String? = nil, bitrateKbps: Int? = nil
    ) -> Preparation.DecisionKey {
        Preparation.DecisionKey(fileId: fileId, startPosition: startPosition, audioOrdinal: audioOrdinal,
                                subtitleIndex: subtitleIndex, burnInSubtitleIndex: burnInSubtitleIndex,
                                quality: quality, bitrateKbps: bitrateKbps)
    }

    func testHandoffKeepsLongerEditionPositionBeyondStoredDuration() async {
        let transfer = DeviceHandoffSnapshot(contentId: "movie", fileId: 42, sourceID: nil,
                                             position: 7_200.5, speed: 1, audioTrackIndex: nil,
                                             subtitleTrackIndex: nil)
        XCTAssertTrue(transfer.permitsEdition(content: "movie", selected: 42, available: [41, 42], duration: 8_100))
        let bridge = PlaybackSessionBridge()
        var request = PlaybackSessionBridge.StartRequest(
            contentId: "movie", preferredFileId: 42, startFromBeginning: false,
            resumePosition: transfer.position, allowNearEndResume: true, handoff: transfer
        )
        let handedOff = await bridge.resolvedStartPosition(
            request, storedPosition: 600, storedDuration: 6_900, selectedDuration: 8_100
        )
        XCTAssertEqual(handedOff, transfer.position)

        request.handoff = nil
        let ordinary = await bridge.resolvedStartPosition(
            request, storedPosition: 600, storedDuration: 6_900, selectedDuration: 8_100
        )
        XCTAssertEqual(ordinary, 6_900 - PlaybackSessionBridge.pastEndBackoff)
    }

    // MARK: - Whether a prepared start still applies

    func testAPreparedStartIsUsedForTheSameEpisodeServerAndNetwork() {
        XCTAssertEqual(Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: stamp(), now: 112), .use)
    }

    func testAnotherEpisodeDropsThePreparedStart() {
        XCTAssertEqual(
            Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: stamp(contentId: "episode-3"), now: 101),
            .discard("episode"))
    }

    func testAnotherServerProfileOrAddressDropsThePreparedStart() {
        let changes: [(String, Preparation.Stamp)] = [
            ("provider", stamp(provider: .emby)),
            ("profile", stamp(profileId: "profile-2")),
            ("signed out", stamp(profileId: nil)),
            ("address", stamp(serverAddress: "http://192.0.2.10:8096")),
        ]
        for (label, wanted) in changes {
            XCTAssertEqual(Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: wanted, now: 101),
                           .discard("server"), label)
        }
    }

    func testANetworkChangeDropsThePreparedStart() {
        XCTAssertEqual(
            Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: stamp(networkGeneration: 5), now: 101),
            .discard("network"))
    }

    func testAPreparedStartExpires() {
        let limit = Preparation.maximumAge
        XCTAssertEqual(Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: stamp(), now: 100 + limit), .use)
        XCTAssertEqual(Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: stamp(), now: 100.5 + limit),
                       .discard("expired"))
        // A clock that ran backwards (a restart) isn't trusted either.
        XCTAssertEqual(Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: stamp(), now: 99),
                       .discard("expired"))
    }

    func testTheEpisodeIsCheckedBeforeAnythingElse() {
        let wanted = stamp(contentId: "episode-3", provider: .emby, networkGeneration: 9)
        XCTAssertEqual(Preparation.verdict(prepared: stamp(), preparedAt: 100, wanted: wanted, now: 10_000),
                       .discard("episode"))
    }

    // MARK: - Whether a negotiated answer is asked for again

    func testTheSameChoicesReuseTheNegotiatedAnswer() {
        XCTAssertNil(Preparation.decisionChange(prepared: key(), wanted: key()))
    }

    func testAChangedChoiceAsksAgainAndNamesWhatChanged() {
        let changes: [(String, Preparation.DecisionKey)] = [
            ("version", key(fileId: 43)),
            ("audio", key(audioOrdinal: 2)),
            ("audio", key(audioOrdinal: nil)),
            ("subtitle", key(subtitleIndex: 3)),
            ("subtitle", key(burnInSubtitleIndex: 5)),
            ("quality", key(quality: "vivid-1080p")),
            ("quality", key(bitrateKbps: 10_000)),
            ("position", key(startPosition: 12)),
        ]
        for (expected, wanted) in changes {
            XCTAssertEqual(Preparation.decisionChange(prepared: key(), wanted: wanted), expected)
        }
    }

    func testAVersionChangeIsNamedAheadOfTheChoicesThatFollowFromIt() {
        // Another file usually brings other tracks and another start with it.
        let wanted = key(fileId: 43, startPosition: 30, audioOrdinal: 0, quality: "original")
        XCTAssertEqual(Preparation.decisionChange(prepared: key(), wanted: wanted), "version")
    }

    // MARK: - What the player asks to have prepared

    private func preparedStarts(_ model: PlayerViewModel) -> [PlaybackSessionBridge.StartRequest] {
        model.testRecorder?.preparedNextStarts ?? []
    }

    func testNextUpPreparesTheStartThatPlayNowThenSends() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        XCTAssertEqual(preparedStarts(model), [], "nothing before Next Up shows")

        model.updateNextUpPresentation(for: 3_590)

        XCTAssertTrue(model.showNextUpScreen)
        let prepared = try XCTUnwrap(preparedStarts(model).last)
        XCTAssertEqual(prepared.contentId, PlayerPolishFixture.nextContentId)
        // No subtitle is asked of the server at start, and the episode
        // starts at its own resume point.
        XCTAssertEqual(prepared.preferredSubtitleTrackIndex, -1)
        XCTAssertNil(prepared.resumePosition)
        XCTAssertFalse(prepared.allowNearEndResume)

        model.playNextEpisodeNow()

        let sent = try XCTUnwrap(model.lastLoadRequest)
        XCTAssertEqual(sent.contentId, PlayerPolishFixture.nextContentId)
        XCTAssertEqual(
            model.sessionStartRequest(for: sent, resumePosition: nil, allowNearEndResume: false), prepared,
            "what was prepared is what the start asks for")
    }

    func testAQualityThatCarriesOverIsPreparedWithItsCap() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.activeQualityId = PlaybackFallbackMode.fullHD.rawValue
        model.activeBandwidthCap = .inEffect(10_000)

        model.updateNextUpPresentation(for: 3_590)

        let prepared = try XCTUnwrap(preparedStarts(model).last)
        XCTAssertEqual(prepared.preferredQualityOverride, PlaybackFallbackMode.fullHD.rawValue)
        XCTAssertEqual(prepared.carriedBandwidthCap, .inEffect(10_000))
    }

    func testNextUpWithAutoplayOffStillPreparesForPlayNow() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.settings.setAutoPlayNextEpisode(false)

        model.showNextUpNow()

        XCTAssertTrue(model.showNextUpScreen)
        XCTAssertNil(model.nextUpCountdownTask)
        XCTAssertEqual(preparedStarts(model).last?.contentId, PlayerPolishFixture.nextContentId)
    }

    func testADownloadPreparesNothing() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400, offline: true).model
        let next = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"fixture-episode-2","seasonNumber":1,"episodeNumber":2,"title":"The next one"}"#.utf8
        ))
        model.nextUpEpisode = PlayerNextUpEpisode(episode: next, seriesId: "fixture-series",
                                                  seriesTitle: "Fixture series")
        model.showNextUpScreen = true

        model.prepareNextEpisodeStart()

        XCTAssertEqual(preparedStarts(model), [], "a download plays from the device")
    }

    func testNothingIsPreparedWithoutANextEpisodeOrOnceItIsLoading() throws {
        let model = try PlayerPolishFixture.make(in: self, position: 3_400).model
        model.showNextUpScreen = true

        model.nextUpEpisode = nil
        model.prepareNextEpisodeStart()
        XCTAssertEqual(preparedStarts(model), [], "no next episode")

        let current = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"fixture-episode-1","seasonNumber":1,"episodeNumber":1,"title":"Pilot"}"#.utf8
        ))
        model.nextUpEpisode = PlayerNextUpEpisode(episode: current, seriesId: "fixture-series",
                                                  seriesTitle: "Fixture series")
        model.prepareNextEpisodeStart()
        XCTAssertEqual(preparedStarts(model), [], "the candidate is already the one loaded")

        let next = try JSONDecoder().decode(EpisodeListItem.self, from: Data(
            #"{"contentId":"fixture-episode-2","seasonNumber":1,"episodeNumber":2,"title":"The next one"}"#.utf8
        ))
        model.nextUpEpisode = PlayerNextUpEpisode(episode: next, seriesId: "fixture-series",
                                                  seriesTitle: "Fixture series")
        model.isNextUpTransitioning = true
        model.prepareNextEpisodeStart()
        XCTAssertEqual(preparedStarts(model), [], "the next episode is already loading")
        model.isNextUpTransitioning = false
        model.prepareNextEpisodeStart()
        XCTAssertEqual(preparedStarts(model).count, 1)
    }

    func testCachedHomeArtworkStillLetsAFilmShowNextUp() async throws {
        let model = try PlayerPolishFixture.make(in: self).model
        model.nextUpEpisode = nil
        let film = try PlayerPolishFixture.watchDetail(type: "movie")
        model.currentWatchDetail = film
        let items = try JSONDecoder().decode([SectionItem].self, from: Data("""
            [{"contentId":"fixture-episode-1","type":"movie","title":"Playing","backdropUrl":"current"},
             {"contentId":"other-film","type":"movie","title":"Other","backdropUrl":"wide"},
             {"contentId":"other-film","type":"movie","title":"Other","backdropUrl":"duplicate"}]
            """.utf8))
        let row = ResolvedSection(id: "resume", sectionType: "continue_watching", title: "Resume",
                                  featured: false, itemLimit: nil, totalCount: nil, isCustom: false,
                                  customized: false, items: items)
        let cache = ResponseCache.shared
        let original: SectionsResponse? = cache.get(CacheKey.homeSections)
        defer {
            if let original { cache.set(original, for: CacheKey.homeSections) }
            else { cache.remove(CacheKey.homeSections) }
        }
        cache.set(SectionsResponse(sections: [row]), for: CacheKey.homeSections)
        XCTAssertFalse(model.canShowNextUpScreen)
        model.loadNextUpOnDeckItems(for: film)
        await model.nextUpOnDeckTask?.value
        XCTAssertFalse(model.isLoadingNextUpOnDeck)
        XCTAssertTrue(model.canShowNextUpScreen)
        XCTAssertEqual(model.nextUpCarouselItems.map(\.contentId), ["other-film"])
        XCTAssertEqual(model.nextUpCarouselItems.first?.artworkUrl, "wide")
    }

    func testLateCompletionCannotSuppressARewatch() async {
        await PlaybackSessionBridge().checkCompletionAcrossStarts()
    }

    // MARK: - The trace

    func testAStartsResolutionIsHeldForTheNextTrace() {
        // Only checks the calls are safe in either order; the trace itself
        // writes to the device log.
        PlaybackTrialTrace.sessionResolved(milliseconds: 12, prepared: "decision")
        PlaybackTrialTrace.sessionResolved(milliseconds: nil, prepared: "")
        XCTAssertEqual(PlaybackSessionBridge.PreparedStartUse.decision.token, "decision")
        XCTAssertEqual(PlaybackSessionBridge.PreparedStartUse.metadata(decisionChange: "audio").token, "metadata")
        XCTAssertEqual(PlaybackSessionBridge.PreparedStartUse.none.token, "none")
    }
}

private extension PlaybackSessionBridge {
    func checkCompletionAcrossStarts() {
        sessionId = "first"
        let queued = progressCompletions
        queued.contentIds.insert("movie")
        XCTAssertNil(progressCompletions.pending("movie"))
        XCTAssertEqual(progressCompletions.pending("other"), "other")
        sessionId = nil
        sessionId = "second"
        queued.contentIds.insert("other")
        XCTAssertEqual(progressCompletions.pending("movie"), "movie")
        XCTAssertEqual(progressCompletions.pending("other"), "other")
    }
}
