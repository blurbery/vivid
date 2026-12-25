import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A speed picked during an episode is remembered for its series on this
/// device, and is known before the next load opens.
///
/// The loads are real up to opening the stream. Each prepared session names
/// none, so it stops there, after the player has learnt what it is opening.
@MainActor
final class SeriesSpeedTests: XCTestCase {
    // MARK: What is saved

    /// The choice as versions before the speed saved and read it.
    private struct EarlierChoice: Codable {
        var audio: String?
        var subtitles: PlayerViewModel.PrefsSnapshot?
    }

    private let key = "vivid.seriesTracks.v1"

    func testChoicesSavedByAnEarlierVersionAreKept() throws {
        let defaults = try suite()
        let saved = ["one": ["a": EarlierChoice(audio: "ja", subtitles: PlayerViewModel.viewingSubtitlePrefs(for: nil))]]
        defaults.set(try JSONEncoder().encode(saved), forKey: key)

        let store = SeriesTrackPreferences(defaults: defaults)
        XCTAssertNil(store.choices(for: "one")["a"]?.speed)
        store.update(profile: "one", series: "a") { $0.speed = 1.5 }

        let choice = SeriesTrackPreferences(defaults: defaults).choices(for: "one")["a"]
        XCTAssertEqual(choice?.audio, "ja")
        XCTAssertEqual(choice?.subtitles?.mode, .off)
        XCTAssertEqual(choice?.speed, 1.5)
    }

    func testAnEarlierVersionStillReadsTheTracks() throws {
        let defaults = try suite()
        let store = SeriesTrackPreferences(defaults: defaults)
        store.update(profile: "one", series: "a") { $0.audio = "ja"; $0.speed = 1.5 }
        store.update(profile: "one", series: "b") { $0.speed = 2 }

        let data = try XCTUnwrap(defaults.data(forKey: key))
        let read = try JSONDecoder().decode([String: [String: EarlierChoice]].self, from: data)
        XCTAssertEqual(read["one"]?["a"]?.audio, "ja")
        XCTAssertNil(read["one"]?["b"]?.audio)
    }

    func testASpeedAloneIsAChoiceAndClearsByItself() throws {
        let defaults = try suite()
        let store = SeriesTrackPreferences(defaults: defaults)
        store.update(profile: "one", series: "a") { $0.speed = 1.5 }
        store.update(profile: "one", series: "b") { $0.audio = "ja"; $0.speed = 1.25 }
        store.update(profile: "two", series: "a") { $0.speed = 2 }
        XCTAssertEqual(SeriesTrackPreferences(defaults: defaults).choices(for: "one")["a"]?.speed, 1.5)

        store.clearSpeeds(profile: "one")
        let restored = SeriesTrackPreferences(defaults: defaults)
        XCTAssertNil(restored.choices(for: "one")["a"])
        XCTAssertNil(restored.choices(for: "one")["b"]?.speed)
        XCTAssertEqual(restored.choices(for: "one")["b"]?.audio, "ja")
        XCTAssertEqual(restored.choices(for: "two")["a"]?.speed, 2)
    }

    // MARK: Picking

    func testAPickDuringAnEpisodeIsTheSeriesAndNotTheSavedSpeed() throws {
        let (model, store) = try player(savedSpeed: 1.25)
        model.setPlaybackSpeed(1.5)

        XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)
        XCTAssertEqual(model.settings.playbackSpeed, 1.25, "films and other series keep the saved speed")
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.5)
    }

    func testNormalSpeedForgetsTheChoiceAndStaysNormal() async throws {
        let (model, store) = try player(savedSpeed: 1.25)
        model.setPlaybackSpeed(1.5)
        model.setPlaybackSpeed(1)

        XCTAssertTrue(store.choices(for: "one").isEmpty)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1)
        try await load("fixture-episode-2", series: "fixture-series", in: model)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1, "not back to the saved 1.25")
    }

    func testAFilmRemembersNothing() throws {
        let (model, store) = try player(savedSpeed: 1)
        model.currentWatchDetail = try PlayerPolishFixture.watchDetail(type: "movie")
        model.setPlaybackSpeed(1.5)

        XCTAssertTrue(store.choices(for: "one").isEmpty)
        XCTAssertEqual(model.settings.playbackSpeed, 1.5, "as it always has")
    }

    func testHoldingForDoubleSpeedIsNeverSaved() throws {
        let (model, store) = try player(savedSpeed: 1)
        model.beginHoldFastForward()
        XCTAssertTrue(model.isHoldFastForwarding)
        model.endHoldFastForward()
        XCTAssertTrue(store.choices(for: "one").isEmpty)

        model.setPlaybackSpeed(1.5)
        model.beginHoldFastForward()
        XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)
        model.endHoldFastForward()
        XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 1.5)
    }

    func testAnotherProfileChosenMeanwhileIsNotGivenThePick() throws {
        let (model, store) = try player(savedSpeed: 1.25)
        model.viewingProfile = { "two" }
        model.setPlaybackSpeed(1.5)

        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5)
        XCTAssertTrue(store.choices(for: "one").isEmpty)
        XCTAssertTrue(store.choices(for: "two").isEmpty)
        XCTAssertEqual(model.settings.playbackSpeed, 1.25)
    }

    // MARK: Prism and handoff

    func testTheGroupsSpeedWinsAndIsNeverSaved() async throws {
        let (model, store) = try player(savedSpeed: 1)
        store.update(profile: "one", series: "fixture-series") { $0.speed = 1.5 }
        model.prismGroupRate = 1.25
        try await load("fixture-episode-2", series: "fixture-series", in: model)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.25)
        XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)

        model.prismSessionEnded()
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5, "the viewer's own comes back")
    }

    func testAPickDuringASessionIsTheGroupsAndIsNeverSaved() throws {
        let (model, store) = try player(savedSpeed: 1)
        store.update(profile: "one", series: "fixture-series") { $0.speed = 1.5 }
        let coordinator = PrismSyncCoordinator(transport: SilentTransport(), mayStartGroup: false)
        PrismCenter.shared.attachForTesting(coordinator, player: model, title: nil)
        defer { PrismCenter.shared.attachForTesting(nil, player: nil, title: nil) }

        for speed in [2, 1] as [Double] {
            model.setPlaybackSpeed(speed)
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, speed)
            XCTAssertEqual(self.speed(of: "fixture-series", in: store), 1.5)
        }
        XCTAssertEqual(model.settings.playbackSpeed, 1)
    }

    func testAHandedOverSpeedWinsUntilTheNextEpisodeAndIsNeverSaved() async throws {
        let (model, store) = try player(savedSpeed: 1)
        store.update(profile: "one", series: "fixture-series") { $0.speed = 1.5 }
        model.handoffSpeed = 2
        try await load(PlayerPolishFixture.contentId, series: "fixture-series", in: model)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 2)
        XCTAssertEqual(model.vividPlaybackController.requestedRate, 2)
        XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)

        try await load("fixture-episode-2", series: "fixture-series", in: model)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5)
    }

    // MARK: Starting

    /// The engine itself is told, even though nothing plays yet: a speed the
    /// controller only held until playback ran would change after the start.
    func testALoadOpensAtItsSeriesSpeed() async throws {
        let (model, store) = try player(savedSpeed: 1.25)
        store.update(profile: "one", series: "fixture-series") { $0.speed = 1.5 }
        store.update(profile: "one", series: "other-series") { $0.speed = 2 }
        model.vividPlaybackController.pause()

        for (contentId, series, expected) in [
            ("fixture-episode-2", "fixture-series", 1.5), ("other", "other-series", 2), ("new", "new-series", 1.25),
            ("fixture-episode-3", "fixture-series", 1.5), ("film", nil, 1.25),
        ] as [(String, String?, Double)] {
            try await load(contentId, series: series, in: model)
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, expected, contentId)
            XCTAssertEqual(model.vividPlaybackController.requestedRate, Float(expected), contentId)
            XCTAssertEqual(model.vividPlaybackController.engine.openingRate, Float(expected), contentId)
        }
    }

    /// A download can have a manifest that names no series.
    func testADownloadGoesByItsRecordsSeries() throws {
        let (model, store) = try player(savedSpeed: 1)
        model.offlinePlaybackContext = .init(downloadId: "download", mediaItemId: "episode", seriesKey: "series")
        let detail = try self.detail("episode", series: nil, type: "episode")
        model.currentWatchDetail = detail
        model.setPlaybackSpeed(1.5)
        XCTAssertEqual(speed(of: "series", in: store), 1.5)

        model.seriesSpeed = nil
        model.takeSeriesSpeed(for: detail)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5)
    }

    func testAResetLeavesTheEpisodePlayingAlone() async throws {
        let (model, store) = try player(savedSpeed: 1)
        let epoch = model.activeVividLoadEpoch
        try await load(PlayerPolishFixture.contentId, series: "fixture-series", in: model)
        // Playing again, as if its stream had opened.
        model.activeVividLoadEpoch = epoch
        model.setPlaybackSpeed(1.5)
        XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)
        store.update(profile: "one", series: "fixture-series") { $0.speed = nil }

        // As a quality change or a retry.
        try await load(PlayerPolishFixture.contentId, series: "fixture-series", in: model)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.5)
        try await load("fixture-episode-2", series: "fixture-series", in: model)
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1)
    }

    // MARK: Picking while a title loads

    func testAPickWhileATitleLoadsIsSavedWhenItOpens() throws {
        for (type, picked) in [("episode", 2), ("episode", 1), ("movie", 2)] as [(String, Double)] {
            let (model, store) = try player(savedSpeed: 1.25)
            store.update(profile: "one", series: "fixture-series") { $0.speed = 1.5 }
            model.startedVividLoadEpoch = nil
            model.currentWatchDetail = nil
            model.setPlaybackSpeed(picked)
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, picked, "shown at once")

            let detail = try PlayerPolishFixture.watchDetail(type: type)
            model.currentWatchDetail = detail
            model.takeSeriesSpeed(for: detail)
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, picked)
            XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5, "it can still fail to open")
            XCTAssertEqual(model.settings.playbackSpeed, 1.25)

            model.handleVividEvent(.init(epoch: try XCTUnwrap(model.activeVividLoadEpoch), event: .firstFrame))
            let isFilm = type == "movie"
            XCTAssertEqual(speed(of: "fixture-series", in: store), isFilm ? 1.5 : picked == 1 ? nil : picked)
            XCTAssertEqual(model.settings.playbackSpeed, isFilm || picked == 1 ? picked : 1.25)
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, picked)
            XCTAssertEqual(model.vividPlaybackController.requestedRate, Float(picked))
        }
    }

    /// Before the title's details arrive, and after them: the prepared
    /// session names no stream, so its load always ends there.
    func testAPickIsDroppedWhenTheLoadFails() async throws {
        for (contentId, series, own) in [("fixture-episode-2", "fixture-series", 1.5), ("film", nil, 1.25)]
            as [(String, String?, Double)] {
            for hasDetails in [false, true] {
                let (model, store) = try player(savedSpeed: 1.25)
                store.update(profile: "one", series: "fixture-series") { $0.speed = 1.5 }
                try await load(contentId, series: series, in: model) {
                    model.setPlaybackSpeed(2)
                    XCTAssertEqual(model.prismEffectivePlaybackSpeed, 2)
                    if !hasDetails { throw URLError(.badServerResponse) }
                }
                // The engine was still to open at the pick.
                if hasDetails { XCTAssertEqual(model.vividPlaybackController.engine.openingRate, 2) }
                XCTAssertEqual(speed(of: "fixture-series", in: store), 1.5)
                XCTAssertEqual(model.settings.playbackSpeed, 1.25)
                try await load(contentId, series: series, in: model)
                XCTAssertEqual(model.prismEffectivePlaybackSpeed, own)
            }
        }
    }

    /// A title loading shows its own speed when Next Up or the queue names
    /// its series, and the saved one until its details say, never the speed
    /// of the series before it.
    func testTheSpeedOfTheTitleBeforeIsNotShownWhileAnotherLoads() async throws {
        for (contentId, series, shown) in [("fixture-episode-2", "fixture-series", 1.5), ("other", "other-series", 1.25)] {
            let (model, _) = try player(savedSpeed: 1.25)
            model.setPlaybackSpeed(1.5)
            try await load(contentId, series: series, in: model) {
                XCTAssertEqual(model.prismEffectivePlaybackSpeed, shown, contentId)
                throw URLError(.badServerResponse)
            }
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, shown, contentId)
        }
    }

    /// Nothing has begun to load while a film's cinema intros are looked up.
    func testAPickDuringTheIntroLookupIsForThatFilmOnly() async throws {
        for (contentId, expected) in [("film", 2), ("other-film", 1.25)] as [(String, Double)] {
            let (model, _) = try player(savedSpeed: 1.25)
            let settings = model.settings
            let introsEnabled = settings.cinemaIntrosEnabled
            settings.cinemaIntrosEnabled = true
            defer { settings.cinemaIntrosEnabled = introsEnabled }
            model.cinemaIntroSource = PlayerViewModel.CinemaIntroSource(
                provider: { .emby },
                plan: { _, _, _ in
                    try? await Task.sleep(for: .seconds(600))
                    return nil
                }
            )
            model.lastLoadRequest = nil
            model.currentWatchDetail = nil
            let film = PlayerViewModel.LoadRequest(
                contentId: "film", preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: true
            )
            XCTAssertTrue(model.beginCinemaIntroLookup(for: film, resumePositionOverride: nil))
            model.setPlaybackSpeed(2)
            XCTAssertEqual(model.prismEffectivePlaybackSpeed, 2)

            // The film itself, or a title a Prism group moved to.
            try await load(contentId, series: nil, in: model) {
                XCTAssertEqual(model.prismEffectivePlaybackSpeed, expected, contentId)
            }
            XCTAssertEqual(model.vividPlaybackController.engine.openingRate, Float(expected), contentId)
        }
    }

    func testAPickIsDroppedWhenAnotherTitleIsChosen() async throws {
        let (model, store) = try player(savedSpeed: 1.25)
        try await load("fixture-episode-2", series: "fixture-series", in: model) {
            model.setPlaybackSpeed(2)
            try await self.load("other", series: "other-series", in: model)
        }
        XCTAssertEqual(model.lastLoadRequest?.contentId, "other")
        XCTAssertEqual(model.prismEffectivePlaybackSpeed, 1.25)
        XCTAssertTrue(store.choices(for: "one").isEmpty)
        XCTAssertEqual(model.settings.playbackSpeed, 1.25)
    }

    // MARK: Helpers

    @MainActor
    private final class SilentTransport: PrismTransport {
        let localPeerID: PrismPeerID = "this-device"
        func send(_ message: PrismWireMessage, to peer: PrismPeerID?) {}
    }

    private func suite() throws -> UserDefaults {
        let name = "vivid-series-speed-" + UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func speed(of series: String, in store: SeriesTrackPreferences) -> Double? {
        store.choices(for: "one")[series]?.speed
    }

    /// Profile "one" playing the first episode of "fixture-series", with its
    /// own store. The fixture puts the saved speed back afterwards.
    private func player(savedSpeed: Double) throws -> (PlayerViewModel, SeriesTrackPreferences) {
        let model = try PlayerPolishFixture.make(in: self).model
        let defaults = try suite()
        let store = SeriesTrackPreferences(defaults: defaults)
        model.seriesTracks = store
        model.editionMemory = EditionMemory(defaults: defaults, activeProfile: { "one" })
        model.viewingProfile = { "one" }
        model.seriesProfileID = "one"
        model.settings.setPlaybackSpeed(savedSpeed)
        // Withdrawn from Now Playing, a player looks up no artwork until
        // something plays, which nothing here does.
        model.nowPlayingWithdrawnAtEnd = true
        model.downloadedCopies.rememberVersion = { _, _, _ in }
        return (model, store)
    }

    private func detail(_ contentId: String, series: String?, type: String) throws -> WatchDetail {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let named = series.map { #","series_id":"\#($0)""# } ?? ""
        return try decoder.decode(WatchDetail.self, from: Data(
            #"{"content_id":"\#(contentId)","type":"\#(type)","title":"Title"\#(named)}"#.utf8))
    }

    /// Loads an episode of `series`, or a film without one. `whileLoading`
    /// runs before the player has learnt anything about it.
    private func load(_ contentId: String, series: String?, in model: PlayerViewModel,
                      whileLoading: @escaping @MainActor () async throws -> Void = {}) async throws {
        let plan = PlaybackEndFixtures.plan(sessionId: "silo-session", durationSeconds: PlayerPolishFixture.duration)
        let prepared = PreparedPlayback(
            watchDetail: try detail(contentId, series: series, type: series == nil ? "movie" : "episode"),
            selectedVersion: PlayerPolishFixture.version(),
            session: PlaybackSessionResponse(
                sessionId: "silo-session", userId: nil, profileId: nil, mediaFileId: 42,
                playMethod: "DirectPlay", position: 900, isPaused: false,
                streamUrl: "", audioTrackIndex: nil, durationSeconds: PlayerPolishFixture.duration,
                subtitleUrls: nil, playbackInfo: nil
            ),
            protocolV3: PreparedPlaybackV3(
                playbackAttemptId: "apple:fixture", planAttemptId: "apple-plan:fixture",
                planAttemptKey: plan.planAttemptKey,
                outputContextId: ApplePlaybackV3Capabilities.snapshot().outputContextId,
                serverFeatures: [PlaybackProtocolV3.planFeature], plan: plan
            )
        )
        model.testRecorder?.prepareFreshPlayback = { _ in
            XCTAssertNil(model.currentWatchDetail)
            try await whileLoading()
            return prepared
        }
        model.beginFreshLoad(
            request: PlayerViewModel.LoadRequest(
                contentId: contentId, preferredFileId: nil, preferredAudioTrackIndex: nil,
                preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
            ),
            progressPosition: nil
        )
        XCTAssertEqual(model.lastLoadRequest?.contentId, contentId)
        await model.freshLoadTask?.value
        // The closure above holds the player.
        model.testRecorder?.prepareFreshPlayback = { _ in throw CancellationError() }
    }
}
