// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Cinema intros: when they play, what the server's two replies become, the
/// requests the lookup makes on Emby and Jellyfin, and how the player moves
/// through them without reporting anything.
@MainActor
final class CinemaIntrosTests: XCTestCase {
    private let movie = "movie1"
    private let jellyfinUser = "11111111111111111111111111111111"

    // MARK: Policy

    func testOnlyAStreamedStartFromTheBeginningOnEmbyOrJellyfinAsks() {
        func mayAsk(enabled: Bool = true, provider: MediaServerProvider = .emby, isDownload: Bool = false,
                    resume: Double? = nil, isShuffle: Bool = false, prism: Bool = false, airPlay: Bool = false) -> Bool {
            CinemaIntroPolicy.mayAsk(enabled: enabled, provider: provider, isDownload: isDownload,
                                     resumePositionOverride: resume, isShuffle: isShuffle,
                                     prismActive: prism, airPlayActive: airPlay)
        }
        XCTAssertTrue(mayAsk())
        XCTAssertTrue(mayAsk(provider: .jellyfin))
        XCTAssertTrue(mayAsk(resume: 0))
        XCTAssertFalse(mayAsk(enabled: false))
        XCTAssertFalse(mayAsk(provider: .silo))
        XCTAssertFalse(mayAsk(isDownload: true))
        XCTAssertFalse(mayAsk(resume: 42))
        XCTAssertFalse(mayAsk(isShuffle: true))
        XCTAssertFalse(mayAsk(prism: true))
        XCTAssertFalse(mayAsk(airPlay: true))
    }

    func testOnlyAMovieWithoutAResumePointQualifies() {
        func feature(_ type: String, ticks: Double = 0) -> CinemaIntroFeature {
            CinemaIntroFeature(type: type, title: nil, resumePositionTicks: ticks)
        }
        XCTAssertTrue(CinemaIntroPolicy.featureQualifies(feature("Movie"), startFromBeginning: false))
        XCTAssertFalse(CinemaIntroPolicy.featureQualifies(feature("Movie", ticks: 6_000_000_000), startFromBeginning: false))
        // Play from Beginning ignores the saved resume point.
        XCTAssertTrue(CinemaIntroPolicy.featureQualifies(feature("Movie", ticks: 6_000_000_000), startFromBeginning: true))
        XCTAssertFalse(CinemaIntroPolicy.featureQualifies(feature("Episode"), startFromBeginning: true))
        XCTAssertFalse(CinemaIntroPolicy.featureQualifies(feature("Trailer"), startFromBeginning: true))
    }

    // MARK: Parsing

    func testFeatureReadsTypeTitleAndResumePoint() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "Id": movie, "Type": "Movie", "Name": " Arrival ", "UserData": ["PlaybackPositionTicks": 12_000_000],
        ])
        XCTAssertEqual(CinemaIntroParsing.feature(data),
                       CinemaIntroFeature(type: "Movie", title: "Arrival", resumePositionTicks: 12_000_000))
        XCTAssertNil(CinemaIntroParsing.feature(nil))
        XCTAssertNil(CinemaIntroParsing.feature(Data("[]".utf8)))
        XCTAssertNil(CinemaIntroParsing.feature(Data(#"{"Name":"No type"}"#.utf8)))
    }

    func testIntrosKeepPlayableVideosOnceInServerOrder() throws {
        let rows: [[String: Any]] = [
            ["Id": "t1", "Type": "Trailer", "MediaType": "Video"],
            ["Id": "v1", "Type": "Video"],
            ["Id": "t1", "Type": "Trailer"],
            ["Id": movie, "Type": "Movie"],
            ["Id": "a1", "Type": "Audio", "MediaType": "Audio"],
            ["Id": "bad/id", "Type": "Video"],
            ["Type": "Video"],
            ["Id": "x1", "Type": "Video", "ExtraType": "Trailer"],
        ]
        let expected = [
            CinemaIntro(contentId: "t1", kind: .trailer),
            CinemaIntro(contentId: "v1", kind: .preRoll),
            CinemaIntro(contentId: "x1", kind: .trailer),
        ]
        let pathID: (String) -> String? = { try? EmbyConnection.id($0) }
        // Emby and Jellyfin answer with a page; a bare list reads the same.
        let page = try JSONSerialization.data(withJSONObject: ["Items": rows, "TotalRecordCount": rows.count])
        XCTAssertEqual(CinemaIntroParsing.intros(page, featureID: movie, pathID: pathID), expected)
        let list = try JSONSerialization.data(withJSONObject: rows)
        XCTAssertEqual(CinemaIntroParsing.intros(list, featureID: movie, pathID: pathID), expected)
        XCTAssertEqual(CinemaIntroParsing.intros(nil, featureID: movie, pathID: pathID), [])
        XCTAssertEqual(CinemaIntroParsing.intros(Data("oops".utf8), featureID: movie, pathID: pathID), [])
    }

    func testALongListIsCut() throws {
        let rows = (0..<25).map { ["Id": "t\($0)", "Type": "Trailer"] }
        let data = try JSONSerialization.data(withJSONObject: ["Items": rows])
        let intros = CinemaIntroParsing.intros(data, featureID: movie, pathID: { $0 })
        XCTAssertEqual(intros.count, CinemaIntroPolicy.maximumIntros)
        XCTAssertEqual(intros.first?.contentId, "t0")
    }

    // MARK: Lookup

    private func stubSession(_ handler: @escaping @Sendable (URLRequest) -> (Int, Any)) -> URLSession {
        CinemaIntroStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CinemaIntroStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            CinemaIntroStub.handler = nil
        }
        return session
    }

    private func embyConnection(item: [String: Any], intros: (Int, Any)) -> EmbyConnection {
        let itemPath = "/emby/Users/user-1/Items/\(movie)"
        nonisolated(unsafe) let item = item
        nonisolated(unsafe) let intros = intros
        let session = stubSession { request in
            switch request.url?.path {
            case itemPath: return (200, item)
            case itemPath + "/Intros": return intros
            default: return (404, [String: Any]())
            }
        }
        return EmbyConnection(serverURL: "https://media.example.test", token: nil, userID: "user-1",
                              identity: nil, sessionOverride: session)
    }

    func testEmbyLookupAsksForTheMovieAndItsIntros() async {
        let connection = embyConnection(item: ["Id": movie, "Type": "Movie", "Name": "Arrival"],
                                        intros: (200, twoIntrosReply()))
        let plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: false, emby: connection)
        XCTAssertEqual(plan, CinemaIntroPlan(featureTitle: "Arrival", intros: [
            CinemaIntro(contentId: "trailer1", kind: .trailer),
            CinemaIntro(contentId: "preroll1", kind: .preRoll),
        ]))
    }

    func testEmbyLookupPlaysTheTitleStraightAwayWhenThereIsNothingToPlayFirst() async {
        let movieItem: [String: Any] = ["Id": movie, "Type": "Movie", "Name": "Arrival"]
        // No intros configured.
        var connection = embyConnection(item: movieItem, intros: (200, ["Items": [], "TotalRecordCount": 0]))
        var plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: true, emby: connection)
        XCTAssertNil(plan)
        // The list refused or missing.
        connection = embyConnection(item: movieItem, intros: (500, [String: Any]()))
        plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: true, emby: connection)
        XCTAssertNil(plan)
        // An episode.
        connection = embyConnection(item: ["Id": movie, "Type": "Episode"], intros: (200, twoIntrosReply()))
        plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: true, emby: connection)
        XCTAssertNil(plan)
        // A movie that resumes, unless it's played from the beginning.
        let resuming: [String: Any] = ["Id": movie, "Type": "Movie", "UserData": ["PlaybackPositionTicks": 9_000_000_000]]
        connection = embyConnection(item: resuming, intros: (200, twoIntrosReply()))
        plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: false, emby: connection)
        XCTAssertNil(plan)
        connection = embyConnection(item: resuming, intros: (200, twoIntrosReply()))
        plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: true, emby: connection)
        XCTAssertEqual(plan?.intros.count, 2)
        // An ID that can't go in a path asks for nothing.
        plan = await CinemaIntroLookup.plan(contentId: "bad/id", startFromBeginning: true, emby: connection)
        XCTAssertNil(plan)
    }

    func testJellyfinLookupUsesTheCurrentAndTheOlderRoutes() async {
        for (legacy, itemPath) in [
            (false, "/jellyfin/Items/\(movie)"),
            (true, "/jellyfin/Users/\(jellyfinUser)/Items/\(movie)"),
        ] {
            let session = stubSession { request in
                switch request.url?.path {
                case itemPath: return (200, ["Id": "movie1", "Type": "Movie", "Name": "Arrival"])
                case itemPath + "/Intros": return (200, twoIntrosReply())
                default: return (404, [String: Any]())
                }
            }
            let connection = JellyfinConnection(
                serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: jellyfinUser,
                identity: nil, sessionOverride: session)
            let plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: false,
                                                    jellyfin: connection, legacy: legacy)
            XCTAssertEqual(plan?.featureTitle, "Arrival", "legacy \(legacy)")
            XCTAssertEqual(plan?.intros.map(\.contentId), ["trailer1", "preroll1"], "legacy \(legacy)")
            session.invalidateAndCancel()
        }
    }

    func testSiloHasNoIntros() async {
        let plan = await CinemaIntroLookup.plan(contentId: movie, startFromBeginning: true, provider: .silo)
        XCTAssertNil(plan)
    }

    // MARK: The player

    private let intros = [
        CinemaIntro(contentId: "trailer1", kind: .trailer),
        CinemaIntro(contentId: "preroll1", kind: .preRoll),
    ]

    /// A player part-way through the first of two intros before a movie.
    private func playerOnFirstIntro() throws -> (model: PlayerViewModel, recorder: PlayerTestRecorder) {
        let model = try PlayerPolishFixture.make(in: self, position: 20).model
        let recorder = try XCTUnwrap(model.testRecorder)
        let feature = PlayerViewModel.LoadRequest(
            contentId: movie, preferredFileId: 7, preferredAudioTrackIndex: 1,
            preferredSubtitleTrackIndex: nil, preferredSidecarSubtitleTrackId: nil, startFromBeginning: false
        )
        model.cinemaIntroQueue = PlayerViewModel.CinemaIntroQueue(
            feature: feature, featureResumePositionOverride: nil, featureTitle: "Arrival", intros: intros
        )
        model.lastLoadRequest = .cinemaIntro(intros[0])
        model.nextUpEpisode = nil
        model.hasStartedPlayback = true
        model.duration = 150
        return (model, recorder)
    }

    func testAnIntroIsNeverEligibleForProgressOrCompletion() throws {
        let (model, recorder) = try playerOnFirstIntro()
        XCTAssertTrue(model.isPlayingCinemaIntro)
        XCTAssertFalse(model.progressIsEligible)
        // 90% of the way through, and its end, complete nothing.
        model.updatePlaybackCompletion(at: 149)
        model.updatePlaybackCompletion(at: 150, endedNaturally: true)
        XCTAssertNil(model.completedPlaybackContentId)
        XCTAssertFalse(model.progressIsEligible)
        XCTAssertFalse(recorder.entries.contains { entry in
            if case .watchedMutation = entry { return true }
            return false
        })
        XCTAssertTrue(model.completedContentIdsNeedingDetailAdvance.isEmpty)
    }

    func testThePromptNamesTheIntroAndTheMovie() throws {
        let (model, _) = try playerOnFirstIntro()
        let first = try XCTUnwrap(model.cinemaIntroPrompt)
        XCTAssertEqual(first.kindLabel, "Trailer 1 of 2")
        XCTAssertEqual(first.upNextLabel, "Up next: Arrival")
        XCTAssertTrue(first.offersSkipAll)
        XCTAssertTrue(model.showCinemaIntroSkip)

        model.skipCinemaIntro()
        let last = try XCTUnwrap(model.cinemaIntroPrompt)
        XCTAssertEqual(last.kindLabel, "Pre-roll 2 of 2")
        XCTAssertFalse(last.offersSkipAll)

        let alone = PlayerViewModel.CinemaIntroPrompt(kind: .preRoll, position: 1, count: 1, featureTitle: nil)
        XCTAssertEqual(alone.kindLabel, "Pre-roll")
        XCTAssertNil(alone.upNextLabel)
        XCTAssertFalse(alone.offersSkipAll)
    }

    func testSkipPlaysTheNextIntroAndThenTheMovieAsItWasAskedFor() throws {
        let (model, _) = try playerOnFirstIntro()
        model.viewingAudioLanguage = "fr"

        model.skipCinemaIntro()
        XCTAssertEqual(model.lastLoadRequest?.contentId, "preroll1")
        XCTAssertEqual(model.lastLoadRequest?.cinemaIntro, intros[1])
        XCTAssertEqual(model.lastLoadRequest?.startFromBeginning, true)
        XCTAssertEqual(model.cinemaIntroQueue?.index, 1)
        XCTAssertNil(model.viewingAudioSeedOrdinal)
        XCTAssertFalse(model.progressIsEligible)

        model.skipCinemaIntro()
        XCTAssertEqual(model.lastLoadRequest?.contentId, movie)
        XCTAssertNil(model.lastLoadRequest?.cinemaIntro)
        XCTAssertEqual(model.lastLoadRequest?.preferredFileId, 7)
        XCTAssertEqual(model.lastLoadRequest?.startFromBeginning, false)
        XCTAssertNil(model.cinemaIntroQueue)
        XCTAssertNil(model.cinemaIntroPrompt)
        XCTAssertFalse(model.isPlayingCinemaIntro)
        // The movie is a new viewing, with the detail page's audio pick.
        XCTAssertNil(model.viewingAudioLanguage)
        XCTAssertEqual(model.viewingAudioSeedOrdinal, 1)
        // Only the movie is noted for the detail pages.
        XCTAssertTrue(model.contentIdsNeedingDetailRefresh.contains(movie))
        XCTAssertFalse(model.contentIdsNeedingDetailRefresh.contains("preroll1"))

        // Nothing is left to skip.
        let loads = model.freshLoadGeneration
        model.skipCinemaIntro()
        XCTAssertEqual(model.freshLoadGeneration, loads)
    }

    func testSkipAllGoesStraightToTheMovie() throws {
        let (model, _) = try playerOnFirstIntro()
        model.skipCinemaIntro(all: true)
        XCTAssertEqual(model.lastLoadRequest?.contentId, movie)
        XCTAssertNil(model.cinemaIntroQueue)
    }

    func testAnIntroEndingMovesOnWithoutNextUpOrAWatchedWrite() throws {
        let (model, recorder) = try playerOnFirstIntro()
        model.setSleepTimer(.endOfEpisode)
        // Well short of the duration: an intro's end is never a failure.
        model.currentTime = 40
        model.handleEndOfFile()

        XCTAssertEqual(model.lastLoadRequest?.contentId, "preroll1")
        XCTAssertFalse(model.showNextUpScreen)
        XCTAssertNil(model.error)
        XCTAssertNil(model.completedPlaybackContentId)
        XCTAssertEqual(recorder.entries, [])
        // End of Episode still waits for the movie.
        XCTAssertEqual(model.sleepTimer.choice, .endOfEpisode)
    }

    func testAFailedIntroGoesStraightToTheMovie() throws {
        let (model, recorder) = try playerOnFirstIntro()
        // The first of two fails: the second isn't tried.
        model.finalizeTerminalPlaybackError("The media could not be opened.")
        XCTAssertNil(model.error)
        XCTAssertEqual(model.lastLoadRequest?.contentId, movie)
        XCTAssertNil(model.cinemaIntroQueue)
        XCTAssertEqual(recorder.entries, [])

        // The movie's own failure still ends at Retry.
        model.finalizeTerminalPlaybackError("The media could not be opened.")
        XCTAssertEqual(model.error, "The media could not be opened.")
    }

    func testTheMovieStartsFromItsOwnPositionAndReportsAgain() throws {
        let (model, _) = try playerOnFirstIntro()
        model.currentTime = 140
        model.skipCinemaIntro(all: true)
        // The movie's clock mustn't still be the intro's.
        XCTAssertEqual(model.currentTime, 0)
        XCTAssertEqual(model.duration, 0)
        XCTAssertFalse(model.hasStartedPlayback)
        XCTAssertFalse(model.progressIsEligible)
        // At the movie's first frame its reports are eligible as usual.
        model.hasStartedPlayback = true
        XCTAssertTrue(model.progressIsEligible)
    }

    func testRetryOfAnIntroStaysAnIntro() throws {
        let (model, _) = try playerOnFirstIntro()
        model.retry()
        XCTAssertEqual(model.lastLoadRequest?.cinemaIntro, intros[0])
        XCTAssertEqual(model.cinemaIntroQueue?.index, 0)
        XCTAssertFalse(model.progressIsEligible)
    }

    func testAnyOtherLoadEndsTheIntros() throws {
        let (model, _) = try playerOnFirstIntro()
        // A Prism group's title, say, loads over the intro.
        model.prismLoad(contentId: "group-title", fileId: nil, position: 30)
        XCTAssertEqual(model.lastLoadRequest?.contentId, "group-title")
        XCTAssertNil(model.cinemaIntroQueue)
        XCTAssertFalse(model.isPlayingCinemaIntro)
    }

    func testReloadsOfAnIntroStayAnIntro() {
        let request = PlayerViewModel.LoadRequest.cinemaIntro(intros[0])
        XCTAssertEqual(request.resumingInPlace().cinemaIntro, intros[0])
        let recovered = request.copyForRecovery(
            preferredFileId: 3, preferredAudioTrackIndex: nil, preferredSubtitleTrackIndex: nil,
            preferredSidecarSubtitleTrackId: nil, offlineDownloadId: nil
        )
        XCTAssertEqual(recovered.cinemaIntro, intros[0])
    }

    // MARK: The lookup at the start

    /// A fresh player on an Emby server whose lookup answers `plan`, with
    /// the setting as given for the test and put back afterwards.
    private func freshPlayer(settingOn: Bool, plan: CinemaIntroPlan?) -> (model: PlayerViewModel, asked: AskCount) {
        let settings = PlayerSettings.shared
        let saved = settings.cinemaIntrosEnabled
        settings.cinemaIntrosEnabled = settingOn
        let model = PlayerViewModel()
        model.testRecorder = PlayerTestRecorder()
        let asked = AskCount()
        model.cinemaIntroSource = PlayerViewModel.CinemaIntroSource(
            provider: { .emby },
            plan: { _, _, _ in
                asked.increment()
                return plan
            }
        )
        let retained = TeardownBox(model)
        addTeardownBlock { @MainActor in
            if let model = retained.object {
                model.cleanup()
                await model.waitForCleanupCompletion()
            }
            retained.object = nil
            settings.cinemaIntrosEnabled = saved
        }
        return (model, asked)
    }

    private var twoIntroPlan: CinemaIntroPlan { CinemaIntroPlan(featureTitle: "Arrival", intros: intros) }

    func testWithTheSettingOffAStartLoadsTheTitleAtOnce() {
        let (model, asked) = freshPlayer(settingOn: false, plan: twoIntroPlan)
        model.loadAndPlay(contentId: movie, startFromBeginning: true)
        XCTAssertNil(model.cinemaIntroLookupTask)
        XCTAssertEqual(model.lastLoadRequest?.contentId, movie)
        XCTAssertNil(model.cinemaIntroQueue)
        XCTAssertEqual(asked.value, 0)
    }

    func testAStartAtAPositionLoadsTheTitleAtOnce() {
        let (model, asked) = freshPlayer(settingOn: true, plan: twoIntroPlan)
        model.loadAndPlay(contentId: movie, startFromBeginning: false, resumePositionOverride: 900)
        XCTAssertNil(model.cinemaIntroLookupTask)
        XCTAssertEqual(model.lastLoadRequest?.contentId, movie)
        XCTAssertEqual(asked.value, 0)
    }

    func testWithTheSettingOnAMovieWaitsForItsIntrosAndPlaysTheFirst() async throws {
        let (model, asked) = freshPlayer(settingOn: true, plan: twoIntroPlan)
        model.loadAndPlay(contentId: movie, preferredFileId: 7, startFromBeginning: true)
        // Nothing loads until the server has answered.
        XCTAssertNil(model.lastLoadRequest)
        let lookup = try XCTUnwrap(model.cinemaIntroLookupTask)
        await lookup.value

        XCTAssertEqual(asked.value, 1)
        XCTAssertNil(model.cinemaIntroLookupTask)
        XCTAssertEqual(model.lastLoadRequest?.cinemaIntro, intros[0])
        XCTAssertEqual(model.cinemaIntroQueue?.feature.contentId, movie)
        XCTAssertEqual(model.cinemaIntroQueue?.feature.preferredFileId, 7)
        XCTAssertEqual(model.cinemaIntroPrompt?.upNextLabel, "Up next: Arrival")
        XCTAssertFalse(model.contentIdsNeedingDetailRefresh.contains("trailer1"))
    }

    func testWithNoIntrosTheTitleLoadsAsItWasAskedFor() async throws {
        let (model, _) = freshPlayer(settingOn: true, plan: nil)
        model.loadAndPlay(contentId: movie, preferredFileId: 7, startFromBeginning: false)
        let lookup = try XCTUnwrap(model.cinemaIntroLookupTask)
        await lookup.value
        XCTAssertEqual(model.lastLoadRequest?.contentId, movie)
        XCTAssertNil(model.lastLoadRequest?.cinemaIntro)
        XCTAssertEqual(model.lastLoadRequest?.preferredFileId, 7)
        XCTAssertNil(model.cinemaIntroQueue)
    }

    func testClosingThePlayerDuringTheLookupLoadsNothing() async throws {
        let (model, _) = freshPlayer(settingOn: true, plan: twoIntroPlan)
        model.loadAndPlay(contentId: movie, startFromBeginning: true)
        let lookup = try XCTUnwrap(model.cinemaIntroLookupTask)
        model.cleanup()
        await lookup.value
        XCTAssertNil(model.lastLoadRequest)
        XCTAssertNil(model.cinemaIntroQueue)
    }

    func testAnotherLoadDuringTheLookupWins() async throws {
        let (model, _) = freshPlayer(settingOn: true, plan: twoIntroPlan)
        model.loadAndPlay(contentId: movie, startFromBeginning: true)
        let lookup = try XCTUnwrap(model.cinemaIntroLookupTask)
        model.prismLoad(contentId: "group-title", fileId: nil, position: 30)
        await lookup.value
        XCTAssertEqual(model.lastLoadRequest?.contentId, "group-title")
        XCTAssertNil(model.cinemaIntroQueue)
    }

    func testTheSettingIsOffByDefaultAndSaved() throws {
        let suite = "cinema-intros-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = PlayerSettings(defaults: defaults)
        XCTAssertFalse(settings.cinemaIntrosEnabled)
        settings.cinemaIntrosEnabled = true
        XCTAssertTrue(PlayerSettings(defaults: defaults).cinemaIntrosEnabled)
    }
}

/// Counts the lookups a test's player asked for.
private final class AskCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}

/// The server's list for the lookup tests: a trailer, then a custom intro.
private func twoIntrosReply() -> [String: Any] {
    [
        "Items": [["Id": "trailer1", "Type": "Trailer"], ["Id": "preroll1", "Type": "Video"]],
        "TotalRecordCount": 2,
    ]
}

/// Answers the lookup's requests from a test's handler.
private final class CinemaIntroStub: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: (@Sendable (URLRequest) -> (Int, Any))?
    static var handler: (@Sendable (URLRequest) -> (Int, Any))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let handler = Self.handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        let (status, body) = handler(request)
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]),
              let data = try? JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
