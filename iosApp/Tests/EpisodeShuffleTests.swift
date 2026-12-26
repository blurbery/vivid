import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class EpisodeShuffleTests: XCTestCase {
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let file = EpisodeFile(fileId: 1, resolution: "1080p", codecVideo: "h264", hdr: false,
                                   audioChannels: nil, container: nil, fileSize: nil)

    private func episode(_ id: String, season: Int, number: Int, airDate: String? = nil,
                         files: [EpisodeFile]?) -> EpisodeListItem {
        EpisodeListItem(contentId: id, seasonNumber: season, episodeNumber: number, title: nil, overview: nil,
                        airDate: airDate, runtime: nil, imdbId: nil, tmdbId: nil, tvdbId: nil, stillUrl: nil,
                        stillThumbhash: nil, userData: nil, files: files)
    }

    private func queue(_ episodes: [EpisodeListItem], seed: UInt64 = 7) -> EpisodeShuffleQueue? {
        var generator = SeededGenerator(state: seed)
        return EpisodeShuffleQueue.make(seriesId: "s", seriesTitle: "Show", episodes: episodes, now: now,
                                        using: &generator)
    }

    func testKeepsEveryPlayableRegularEpisodeOnceAndLeavesSpecialsOut() throws {
        let episodes = (1...6).map { episode("e\($0)", season: ($0 + 1) / 2, number: $0, files: [file]) }
            + [episode("special", season: 0, number: 1, files: [file]), episode("e1", season: 1, number: 1, files: [file])]
        let shuffled = try XCTUnwrap(queue(episodes))
        XCTAssertEqual(Set(shuffled.episodes.map(\.contentId)), Set((1...6).map { "e\($0)" }))
        XCTAssertEqual(shuffled.episodes.count, 6, "A repeated episode plays once")
    }

    func testLeavesOutMissingAndUnairedEpisodes() throws {
        let episodes = [
            episode("has-file", season: 1, number: 1, files: [file]),
            episode("missing", season: 1, number: 2, files: []),
            episode("aired", season: 1, number: 3, airDate: "2020-01-01", files: nil),
            episode("unaired", season: 1, number: 4, airDate: "2099-01-01", files: nil),
            episode("unknown", season: 1, number: 5, files: nil),
            episode("early-file", season: 1, number: 6, airDate: "2099-01-01", files: [file]),
        ]
        let shuffled = try XCTUnwrap(queue(episodes))
        XCTAssertEqual(Set(shuffled.episodes.map(\.contentId)), ["has-file", "aired"])
    }

    func testDefaultPlaySkipsUnavailableEpisodesEvenIfInProgress() {
        var missing = episode("missing", season: 1, number: 1, files: [])
        missing.userData = LeafItemUserData(played: false)
        missing.userData?.isInProgress = true
        let future = episode("future", season: 1, number: 2, airDate: "2099-01-01", files: nil)
        let early = episode("early", season: 1, number: 2, airDate: "2099-01-01", files: [file])
        XCTAssertEqual(EpisodeShuffleQueue.defaultEpisode([missing, early], now: now)?.contentId, "early")
        XCTAssertFalse(EpisodeShuffleQueue.canQueue(early, now: now))
        let unknown = episode("unknown", season: 1, number: 3, files: nil)
        XCTAssertNil(EpisodeShuffleQueue.defaultEpisode([missing, future], now: now))
        XCTAssertEqual(EpisodeShuffleQueue.defaultEpisode([missing, future, unknown], now: now)?.contentId, "unknown")
    }

    /// The day a server writes counts from midnight UTC, whatever time follows
    /// it.
    func testAirDatesCountFromMidnightUTC() {
        let days: [(text: String, midnight: TimeInterval)] = [
            ("2024-05-01", 1_714_521_600),
            ("2024-05-01T23:30:00Z", 1_714_521_600),
            ("2024-05-01T00:00:00.0000000Z", 1_714_521_600),
            ("2024-05-01T23:30:00+10:00", 1_714_521_600),
            ("2024-02-29", 1_709_164_800),
            ("2000-02-29", 951_782_400),
            ("1969-12-31", -86_400),
        ]
        // Twice, as a second look at the same text must answer the same.
        for (text, midnight) in days + days {
            let before = Date(timeIntervalSince1970: midnight - 1)
            let after = Date(timeIntervalSince1970: midnight)
            let listed = episode("e", season: 1, number: 1, airDate: text, files: nil)
            let withFile = episode("e", season: 1, number: 1, airDate: text, files: [file])
            let missing = episode("e", season: 1, number: 1, airDate: text, files: [])
            let special = episode("special", season: 0, number: 1, airDate: text, files: [])
            for (now, hasAired) in [(before, false), (after, true)] {
                XCTAssertEqual(EpisodeShuffleQueue.playable([listed], now: now).count, hasAired ? 1 : 0, text)
                XCTAssertEqual(EpisodeShuffleQueue.playable([withFile], now: now).count, hasAired ? 1 : 0, text)
                XCTAssertEqual(EpisodeShuffleQueue.canPlay(listed, now: now), hasAired, text)
                XCTAssertTrue(EpisodeShuffleQueue.canPlay(withFile, now: now), text)
                XCTAssertEqual(EpisodeShuffleQueue.canQueue(withFile, now: now), hasAired, text)
                XCTAssertEqual(EpisodeShuffleQueue.isMissing(missing, now: now), hasAired, text)
                XCTAssertEqual(EpisodeShuffleQueue.canQueueDetail(type: "episode", airDate: text, hasFiles: true, now: now), hasAired, text)
                #if os(tvOS)
                XCTAssertEqual(TVHeroMetadata.releasedEpisodeCount([listed, special], now: now), hasAired ? 2 : 0, text)
                #endif
            }
        }

        // Days that don't exist and text that isn't a day read as the system's
        // own parser reads them, a leap day in the wrong year included.
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withFullDate]
        let odd = ["", " ", "TBA", "2024", "20240501", "2024-1-5", "2024-13-01", "2024-04-31", "2023-02-29",
                   "1900-02-29", "0000-00-00", " 2024-05-01", "2024-05-01 later", "2024/05/01", "٢٠٢٤-٠٥-٠١",
                   // Ten characters, but more than ten bytes.
                   "2024-05-0\u{0661}", "2024-05-01\u{301}", "2024\u{2013}05\u{2013}01",
                   "2024-05-01" + String(repeating: "\u{301}", count: 500)]
        for text in odd + odd {
            let day = parser.date(from: String(text.prefix(10)))
            let listed = episode("listed", season: 1, number: 1, airDate: text, files: nil)
            let withFile = episode("file", season: 1, number: 2, airDate: text, files: [file])
            let missing = episode("missing", season: 1, number: 3, airDate: text, files: [])
            for now in [day?.addingTimeInterval(-1), day, self.now].compactMap({ $0 }) {
                let hasAired = day.map { $0 <= now }
                let playable = EpisodeShuffleQueue.playable([listed, withFile, missing], now: now).map(\.contentId)
                XCTAssertEqual(playable, hasAired == nil ? ["file"] : hasAired == true ? ["listed", "file"] : [], text)
                XCTAssertEqual(EpisodeShuffleQueue.canQueue(listed, now: now), hasAired ?? text.isEmpty, text)
                XCTAssertFalse(EpisodeShuffleQueue.canPlay(missing, now: now), text)
                XCTAssertEqual(EpisodeShuffleQueue.isMissing(missing, now: now), hasAired ?? false, text)
                XCTAssertEqual(EpisodeShuffleQueue.canQueueDetail(type: "episode", airDate: text, hasFiles: true, now: now),
                               hasAired ?? true, text)
                #if os(tvOS)
                let released = TVHeroMetadata.releasedEpisodeCount([listed, withFile, missing], now: now)
                XCTAssertEqual(released, hasAired == nil ? 1 : hasAired == true ? 3 : 0, text)
                #endif
            }
        }
    }

    /// More days than are kept, then all of them again.
    func testEveryDayOfAVeryLongRunIsReadCorrectly() {
        let text = DateFormatter()
        text.locale = Locale(identifier: "en_US_POSIX")
        text.timeZone = .gmt
        text.dateFormat = "yyyy-MM-dd"
        let midnights = (0..<10_500).map { Date(timeIntervalSince1970: Double($0) * 86_400) }
        let episodes = midnights.map { episode("e", season: 1, number: 1, airDate: text.string(from: $0), files: nil) }
        for _ in 0..<2 {
            let wrong = zip(episodes, midnights).filter { episode, midnight in
                !EpisodeShuffleQueue.isPlayable(episode, now: midnight)
                    || EpisodeShuffleQueue.isPlayable(episode, now: midnight.addingTimeInterval(-1))
            }
            XCTAssertEqual(wrong.compactMap(\.0.airDate), [])
        }
    }

    #if os(iOS)
    @MainActor
    func testPlayCanWaitForEpisodesButDisablesWhenNoneAreAvailable() {
        let session = MobileDetailSession()
        session.model.episodes = [episode("missing", season: 1, number: 1, files: [])]
        for series in [false, true] {
            session.model.isLoadingEpisodes = true
            XCTAssertTrue(session.canPlayEpisode(session.playbackEpisode(isSeries: series)))
            session.model.isLoadingEpisodes = false
            XCTAssertFalse(session.canPlayEpisode(session.playbackEpisode(isSeries: series)))
        }
        session.model.episodes.append(episode("next", season: 1, number: 2, files: [file]))
        XCTAssertTrue(session.canPlayEpisode(session.playbackEpisode(isSeries: true)))
    }
    #endif

    @MainActor
    func testInSeasonNextUpDoesNotNeedAnotherSeasonOrTheSeasonList() async throws {
        let page = [
            episode("next", season: 1, number: 3, airDate: "2099-01-01", files: [file]),
            episode("current", season: 1, number: 1, files: [file]),
            episode("missing", season: 1, number: 2, files: []),
        ]
        let next = try await PlayerViewModel.resolveNextUpEpisode(
            contentId: "current", seriesId: "series", seriesTitle: nil, seasonNumber: 1, episodeNumber: 1,
            fetchSeasons: { _ in throw URLError(.timedOut) },
            fetchEpisodes: { _, number in
                guard number == 1 else { throw URLError(.timedOut) }
                return page
            }
        )
        XCTAssertEqual(next?.contentId, "next")
    }

    /// The largest episode number a server can send doesn't crash the check
    /// for the next one.
    @MainActor
    func testAnExtremeEpisodeNumberDoesNotOverflow() async throws {
        let playing = episode("a", season: 1, number: .max, files: [file])
        let copy = episode("b", season: 1, number: .max, files: [file])
        let next = try await PlayerViewModel.resolveNextUpEpisode(
            contentId: "a", seriesId: "series", seriesTitle: nil, seasonNumber: 1, episodeNumber: .max,
            fetchSeasons: { _ in [] }, fetchEpisodes: { _, _ in [playing, copy] }
        )
        XCTAssertEqual(next?.contentId, "b")
        XCTAssertNil(next?.missingEpisode)
    }

    @MainActor
    func testNextUpFindsFirstAvailableEpisodeAcrossSeasonBoundary() async throws {
        let season = try JSONDecoder().decode(Season.self, from: Data(#"{"contentId":"s2","seasonNumber":2,"episodeCount":2}"#.utf8))
        let current = episode("current", season: 1, number: 1, files: [file])
        let missing = episode("missing", season: 2, number: 1, airDate: "2020-01-01", files: [])
        let available = episode("next", season: 2, number: 2, files: [file])
        let next = try await PlayerViewModel.resolveNextUpEpisode(
            contentId: "current", seriesId: "series", seriesTitle: nil, seasonNumber: 1, episodeNumber: 1,
            fetchSeasons: { _ in [season] },
            fetchEpisodes: { _, number in number == 1 ? [current] : [missing, available] }
        )
        XCTAssertEqual(next?.contentId, "next")
        XCTAssertEqual(next?.missingEpisode,
                       PlayerNextUpMissingEpisode(seasonNumber: 2, episodeNumber: 1, isInAnotherSeason: true))
        XCTAssertEqual(next?.missingEpisode?.message, "Season 2, Episode 1 isn't available")
    }

    // MARK: Missing episodes before the next one

    /// Next Up after `current`, from a server that lists `episodes`.
    @MainActor
    private func nextUp(after current: EpisodeListItem, in episodes: [EpisodeListItem]) async throws -> PlayerNextUpEpisode? {
        let seasons = try Set(episodes.map(\.seasonNumber)).map {
            try JSONDecoder().decode(Season.self, from: Data(
                #"{"contentId":"s\#($0)","seasonNumber":\#($0),"episodeCount":1}"#.utf8
            ))
        }
        return try await PlayerViewModel.resolveNextUpEpisode(
            contentId: current.contentId, seriesId: "series", seriesTitle: nil,
            seasonNumber: current.seasonNumber, episodeNumber: current.episodeNumber,
            fetchSeasons: { _ in seasons },
            fetchEpisodes: { _, number in episodes.filter { $0.seasonNumber == number } }
        )
    }

    @MainActor
    func testNextUpNamesTheFirstMissingEpisodeInTheSeason() async throws {
        let current = episode("e1", season: 1, number: 1, files: [file])
        let next = try await nextUp(after: current, in: [
            episode("e4", season: 1, number: 4, files: [file]),
            episode("e3", season: 1, number: 3, airDate: "2020-01-08", files: []),
            episode("e2", season: 1, number: 2, airDate: "2020-01-01T00:00:00.0000000Z", files: []),
            current,
        ])
        XCTAssertEqual(next?.contentId, "e4")
        XCTAssertEqual(next?.missingEpisode,
                       PlayerNextUpMissingEpisode(seasonNumber: 1, episodeNumber: 2, isInAnotherSeason: false))
        XCTAssertEqual(next?.missingEpisode?.message, "Episode 2 isn't available")
    }

    /// The end of the season is missing, so the gap comes before the season
    /// the next episode is in.
    @MainActor
    func testNextUpKeepsAGapAtTheEndOfTheSeasonAcrossTheBoundary() async throws {
        let current = episode("s1e1", season: 1, number: 1, files: [file])
        let next = try await nextUp(after: current, in: [
            current,
            episode("s1e2", season: 1, number: 2, airDate: "2020-01-01", files: []),
            episode("s2e1", season: 2, number: 1, files: [file]),
        ])
        XCTAssertEqual(next?.contentId, "s2e1")
        XCTAssertEqual(next?.missingEpisode?.message, "Episode 2 isn't available")
    }

    @MainActor
    func testNextUpNamesTheFirstEpisodeOfAMissingSeason() async throws {
        let current = episode("s1e1", season: 1, number: 1, files: [file])
        let next = try await nextUp(after: current, in: [
            current,
            episode("s2e1", season: 2, number: 1, airDate: "2020-01-01", files: []),
            episode("s2e2", season: 2, number: 2, airDate: "2020-01-08", files: []),
            episode("s3e1", season: 3, number: 1, files: [file]),
        ])
        XCTAssertEqual(next?.contentId, "s3e1")
        XCTAssertEqual(next?.missingEpisode?.message, "Season 2, Episode 1 isn't available")
    }

    @MainActor
    func testUnairedAndUndatedEpisodesAreNotAGap() async throws {
        let current = episode("e1", season: 1, number: 1, files: [file])
        let next = try await nextUp(after: current, in: [
            current,
            episode("unaired", season: 1, number: 2, airDate: "2099-01-01", files: []),
            episode("undated", season: 1, number: 3, files: []),
            episode("unaired-no-list", season: 1, number: 4, airDate: "2099-01-01", files: nil),
            episode("next", season: 1, number: 5, files: [file]),
        ])
        XCTAssertEqual(next?.contentId, "next")
        XCTAssertNil(next?.missingEpisode)
    }

    /// Nothing missing between the two: consecutive episodes, a number or a
    /// season the server doesn't list, and a gap before the current episode
    /// or after the next one.
    @MainActor
    func testNoGapWithoutAListedMissingEpisodeInBetween() async throws {
        let earlier = episode("s1e1", season: 1, number: 1, airDate: "2020-01-01", files: [])
        let current = episode("s1e2", season: 1, number: 2, files: [file])
        let later = episode("later", season: 9, number: 9, airDate: "2020-01-01", files: [])
        for (season, number) in [(1, 3), (1, 5), (3, 1)] {
            let next = try await nextUp(after: current, in: [
                earlier, current, episode("next", season: season, number: number, files: [file]), later,
            ])
            XCTAssertEqual(next?.contentId, "next", "S\(season)E\(number)")
            XCTAssertNil(next?.missingEpisode, "S\(season)E\(number)")
        }
    }

    /// Specials have no order to be missing from, so one that isn't there
    /// doesn't stop the regular season after them.
    @MainActor
    func testAMissingSpecialIsNotAGapWhileASpecialPlays() async throws {
        let current = episode("s0e1", season: 0, number: 1, files: [file])
        let missing = episode("s0e2", season: 0, number: 2, airDate: "2020-01-01", files: [])
        let first = try await nextUp(after: current, in: [current, missing, episode("s1e1", season: 1, number: 1, files: [file])])
        XCTAssertEqual(first?.contentId, "s1e1")
        XCTAssertNil(first?.missingEpisode)

        let special = try await nextUp(after: current, in: [current, missing, episode("s0e3", season: 0, number: 3, files: [file])])
        XCTAssertEqual(special?.contentId, "s0e3")
        XCTAssertNil(special?.missingEpisode)
    }

    /// A server can list an episode it has a second time, without a file.
    @MainActor
    func testASecondListingOfAnAvailableEpisodeIsNotAGap() async throws {
        let current = episode("e1", season: 1, number: 1, files: [file])
        let next = try await nextUp(after: current, in: [
            current,
            episode("e1-missing", season: 1, number: 1, airDate: "2020-01-01", files: []),
            episode("e2", season: 1, number: 2, files: [file]),
            episode("a-e2-missing", season: 1, number: 2, airDate: "2020-01-01", files: []),
        ])
        XCTAssertEqual(next?.contentId, "e2")
        XCTAssertNil(next?.missingEpisode)
    }

    #if os(tvOS)
    @MainActor
    func testCompletionAdvancesPastMissingAndUnairedEpisodes() throws {
        let season = try JSONDecoder().decode(Season.self, from: Data(#"{"contentId":"s1","seasonNumber":1,"episodeCount":4}"#.utf8))
        var finished = episode("finished", season: 1, number: 1, files: [file])
        finished.userData = LeafItemUserData(played: true)
        var missing = episode("missing", season: 1, number: 2, files: [])
        missing.userData = LeafItemUserData(played: false)
        missing.userData?.isInProgress = true
        let future = episode("future", season: 1, number: 3, airDate: "2099-01-01", files: nil)
        let next = episode("next", season: 1, number: 4, files: [file])
        for active: String? in ["finished", nil] {
            let result = TVDetailPlaybackRules.completionOutcome(
                completed: ["finished"], activeEpisodeId: active, seasons: [season],
                pages: [1: [finished, missing, future, next]]
            )
            XCTAssertEqual(result?.activeEpisodeId, "next")
            XCTAssertEqual(result?.staysPending, false)
        }
    }

    @MainActor
    func testFinishingALaterEpisodeLeavesPlayOnTheUnwatchedOne() throws {
        let seasons = try (1...2).map { number in
            try JSONDecoder().decode(Season.self, from: Data(
                #"{"contentId":"s\#(number)","seasonNumber":\#(number),"episodeCount":2}"#.utf8))
        }
        var watched = episode("shuffled", season: 2, number: 1, files: [file])
        watched.userData = LeafItemUserData(played: true)
        func outcome(_ completed: Set<String>, target: EpisodeListItem) -> TVDetailPlaybackRules.CompletionOutcome? {
            TVDetailPlaybackRules.completionOutcome(
                completed: completed, activeEpisodeId: "target", seasons: seasons,
                pages: [1: [target, episode("after", season: 1, number: 2, files: [file])], 2: [watched]]
            )
        }
        var target = episode("target", season: 1, number: 1, files: [file])
        let shuffled = outcome(["shuffled"], target: target)
        XCTAssertNil(shuffled?.activeEpisodeId)
        XCTAssertNotEqual(shuffled?.staysPending, true)

        target.userData = LeafItemUserData(played: true)
        XCTAssertEqual(outcome(["target", "shuffled"], target: target)?.activeEpisodeId, "after")
    }

    @MainActor
    func testTVResumeWindowIgnoresShortAndNearlyFinishedPositions() {
        XCTAssertNil(TVDetailPlaybackRules.resumePosition(30, duration: 100))
        XCTAssertEqual(TVDetailPlaybackRules.resumePosition(31, duration: 100), 31)
        XCTAssertEqual(TVDetailPlaybackRules.resumePosition(94, duration: 100), 94)
        XCTAssertNil(TVDetailPlaybackRules.resumePosition(95, duration: 100))
    }
    #endif

    func testNothingPlayableMakesNoQueue() {
        XCTAssertNil(queue([episode("special", season: 0, number: 1, files: [file])]))
    }

    func testFollowsTheOrderAndEndsAfterTheLastEpisode() throws {
        let shuffled = try XCTUnwrap(queue((1...5).map { episode("e\($0)", season: 1, number: $0, files: [file]) }))
        let order = shuffled.episodes.map(\.contentId)
        for index in 0..<(order.count - 1) {
            XCTAssertEqual(shuffled.episode(after: order[index])?.contentId, order[index + 1])
        }
        XCTAssertNil(shuffled.episode(after: order[order.count - 1]))
        XCTAssertNil(shuffled.episode(after: "not-in-it"))
    }

    @MainActor
    func testTheHandoffIsTakenOnceOnlyByItsFirstEpisode() throws {
        let shuffled = try XCTUnwrap(queue((1...3).map { episode("e\($0)", season: 1, number: $0, files: [file]) }))
        let first = try XCTUnwrap(shuffled.episodes.first?.contentId)
        let handoff = EpisodeShuffleHandoff()
        handoff.stage(shuffled)
        XCTAssertNil(handoff.take(for: "another"), "Another start clears it")
        XCTAssertNil(handoff.take(for: first))
        handoff.stage(shuffled)
        XCTAssertNotNil(handoff.take(for: first))
        XCTAssertNil(handoff.take(for: first), "One use only")
        handoff.stage(shuffled)
        XCTAssertNil(handoff.take(for: first, now: Date().addingTimeInterval(120)), "Expires after a minute")
    }

    // MARK: Subtitles

    private func prefs(language: String?, mode: SubtitleMode, forcedOnly: Bool = false,
                       fallback: [String] = []) -> PlayerViewModel.PrefsSnapshot {
        PlayerViewModel.PrefsSnapshot(
            preferredLanguage: language, additionalPreferredLanguages: [], mode: mode, showForced: forcedOnly,
            forcedOnly: forcedOnly, preferAccessibilityTracks: false, disableWhenNoLanguageMatch: language != nil,
            trackSignature: nil, fallbackLanguages: fallback
        )
    }

    func testAMissingSubtitleLanguageFallsBackToSettingsThenEnglish() {
        let viewing = prefs(language: "fr", mode: .always)
        let settings = prefs(language: "de", mode: .auto, fallback: ["es"])
        let result = PlayerViewModel.shuffleSubtitlePrefs(viewing, settings: settings)
        XCTAssertEqual(result.preferredLanguage, "fr")
        XCTAssertEqual(result.fallbackLanguages, ["de", "es", "en"])
    }

    func testAFreshShuffleAddsEnglishToSettingsWhenSubtitlesAreOn() {
        let settings = prefs(language: "de", mode: .always)
        let result = PlayerViewModel.shuffleSubtitlePrefs(settings, settings: settings)
        XCTAssertEqual(result.preferredLanguage, "de")
        XCTAssertEqual(result.fallbackLanguages, ["en"])
    }

    /// Auto shows subtitles only for audio outside the viewer's languages,
    /// so English as a backup could put English subtitles over English audio.
    func testAutoIsLeftAlone() {
        let settings = prefs(language: "de", mode: .auto)
        XCTAssertEqual(PlayerViewModel.shuffleSubtitlePrefs(settings, settings: settings).fallbackLanguages, [])
    }

    func testOnlyANetworkFailureReadsAsUnreachable() {
        XCTAssertEqual(EpisodeShuffleQueue.problem(for: URLError(.notConnectedToInternet)), .unreachable)
        XCTAssertEqual(EpisodeShuffleQueue.problem(for: HTTPError.network(underlying: URLError(.timedOut))), .unreachable)
        XCTAssertEqual(EpisodeShuffleQueue.problem(for: HTTPError.http(statusCode: 500, body: nil)), .loadFailed)
        XCTAssertEqual(EpisodeShuffleQueue.problem(for: HTTPError.invalidResponse), .loadFailed)
    }

    func testOffAndForcedOnlyPicksAreKept() {
        let settings = prefs(language: "de", mode: .always)
        let off = prefs(language: nil, mode: .off)
        XCTAssertEqual(PlayerViewModel.shuffleSubtitlePrefs(off, settings: settings).fallbackLanguages, [])
        let forced = prefs(language: "fr", mode: .always, forcedOnly: true)
        XCTAssertEqual(PlayerViewModel.shuffleSubtitlePrefs(forced, settings: settings).fallbackLanguages, [])
    }
}
