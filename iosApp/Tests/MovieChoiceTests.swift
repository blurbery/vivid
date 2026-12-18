import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class MovieChoiceTests: XCTestCase {
    private func item(_ id: String = "a", _ fields: [String: Any] = [:]) throws -> BrowseItem {
        var row = fields
        row["contentId"] = id
        if row["title"] == nil { row["title"] = "Movie" }
        if row["type"] == nil { row["type"] = "movie" }
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: row))
    }

    private func detail(_ versions: [[String: Any]], user: [String: Any] = [:], status: String? = nil,
                        fields: [String: Any] = [:]) throws -> ItemDetail {
        var row: [String: Any] = [
            "contentId": "a", "type": "movie", "title": "Movie", "versions": versions, "userData": user,
        ]
        row["status"] = status
        row.merge(fields) { _, value in value }
        return try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: row))
    }

    @MainActor
    func testOppositePagesCoverOddAndEvenCataloguesOnce() {
        for count in 1...33 {
            for start in 0..<count {
                let order = (0..<count).map { MovieChoiceCatalogue.pageNumber(index: $0, start: start, count: count) }
                XCTAssertEqual(order.sorted(), Array(0..<count))
                XCTAssertEqual(order.first, start)
                if count > 1 { XCTAssertEqual(order[1], (start + (count + 1) / 2) % count) }
            }
        }
    }

    func testWatchedSampleReopensOutstandingSeriesSearch() throws {
        var choice = MovieChoice(unwatched: true, mediaType: .mixed)
        choice.didShow(try item("first"))
        let watched = try item("watched", ["type": "series"])
        let batch = try [item("second"), watched]
        XCTAssertFalse(choice.needsOtherType(in: batch))
        choice.interests = .init(watched: [watched])
        XCTAssertTrue(choice.needsOtherType(in: batch))
    }

    func testEnglishEventsCannotCrowdOutOtherFilms() throws {
        var choice = MovieChoice(language: .original("en"))
        let events = try (1...32).map { try item("event-\($0)", ["title": "UFC \($0): Main Event", "originalLanguage": "en"]) }
        let films = try ["Sunrise", "Moon", "Arrival", "Heat"].map { try item($0, ["title": $0, "originalLanguage": "en"]) }
        let fightNight = try item("night", ["title": "UFC Fight Night: Main Event", "originalLanguage": "en"])
        choice.didShow(fightNight)
        XCTAssertFalse(choice.hasFreshFamily(in: events))
        for _ in films {
            let next = try XCTUnwrap(choice.take(from: events + films))
            XCTAssertTrue(films.contains(next))
            choice.didShow(next)
        }
        XCTAssertNotNil(choice.take(from: events))
    }

    func testRelatedFilmsPreferUnwatchedAndAlternateFamilies() throws {
        var choice = MovieChoice()
        let played = try item("seen", ["title": "Orbit 1", "userState": [
            "played": true, "isFavorite": false, "inWatchlist": false,
        ]])
        let sequel = try item("new", ["title": "Orbit 2"])
        let other = try item("other", ["title": "Dawn 1"])
        XCTAssertEqual(choice.take(from: [played, sequel])?.contentId, "new")
        choice.didShow(sequel)
        choice.didShow(try item("other2", ["title": "Dawn 2"]))
        let third = try item("third", ["title": "Orbit 3"])
        XCTAssertEqual(choice.take(from: [third, other])?.contentId, "third")
        XCTAssertEqual(choice.take(from: [played, other])?.contentId, "other")
        XCTAssertEqual(choice.take(from: [played])?.contentId, "seen")
    }

    func testSavedGenresAndUnwatchedTitlesGuideTheFirstPick() throws {
        var choice = MovieChoice(maxMinutes: 90)
        let saved = try item("saved", ["genres": ["Drama"], "runtime": 100])
        let favourite = try item("fav", ["genres": ["Drama"]])
        choice.interests = .init(saved: [saved], favourites: [favourite])
        let film = try item("film", ["title": "Arrival", "runtime": 90, "genres": ["Drama"]])
        let played = try item("seen", ["title": "Seen", "runtime": 90, "genres": ["Drama"],
                                       "userState": ["played": true, "isFavorite": false, "inWatchlist": false]])
        let other = try item("other", ["title": "Other", "runtime": 90])
        XCTAssertEqual(choice.take(from: [saved, film, other, played])?.contentId, "film")
    }

    func testHiddenMoviesStayLocalToTheirProfileAndCanBeReset() throws {
        let suite = "MovieChoiceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let event = try item("event", ["title": "UFC 1"])
        let related = try item("related", ["title": "UFC Fight Night"])
        let other = try item("film", ["title": "Arrival"])
        var feedback = MovieChoice.Feedback(serverID: "a:b", profileID: "c", defaults: defaults)
        feedback.hide(event)
        var choice = MovieChoice()
        choice.feedback = .init(serverID: "a:b", profileID: "c", defaults: defaults)
        XCTAssertFalse(choice.matches(event))
        XCTAssertEqual(choice.take(from: [event, related, other])?.contentId, "film")
        XCTAssertEqual(choice.take(from: [event, related])?.contentId, "related")
        XCTAssertTrue(MovieChoice.Feedback(serverID: "a", profileID: "b:c", defaults: defaults).isEmpty)
        XCTAssertTrue(MovieChoice.Feedback(serverID: "a:b", profileID: "d", defaults: defaults).isEmpty)
        feedback.reset()
        XCTAssertTrue(MovieChoice.Feedback(serverID: "a:b", profileID: "c", defaults: defaults).isEmpty)
    }

    func testReopeningDoesNotRepeatTheDiscovery() throws {
        let saved = try item("saved", ["title": "Favourite"])
        let other = try item("other", ["title": "Another"])
        var first = MovieChoice()
        first.interests = .init(saved: [saved])
        let pick = try XCTUnwrap(first.take(from: [saved, other]))
        XCTAssertEqual(pick.contentId, "other")
        first.didShow(pick)
        var reopened = MovieChoice()
        reopened.interests = first.interests
        reopened.history = first.history
        XCTAssertEqual(reopened.take(from: [saved, other])?.contentId, "saved")
        XCTAssertEqual(reopened.take(from: [other])?.contentId, "other")
    }

    func testMatchedRowAndBlankDetailStillRequireAFileWithinTheLimit() throws {
        let choice = MovieChoice(maxMinutes: 90)
        XCTAssertTrue(choice.matches(try item("a", ["status": "matched", "runtime": 90])))
        let files = [["fileId": 1, "duration": 5400]]
        XCTAssertEqual(choice.version(in: try detail(files, status: ""))?.fileId, 1)
        XCTAssertNil(choice.version(in: try detail([], status: "")))
        XCTAssertNil(choice.version(in: try detail(files, status: "missing")))
        XCTAssertNil(choice.version(in: try detail([["fileId": 1, "duration": 5401]], status: "")))
    }

    func testOriginalLanguageAndAudioAreIndependent() throws {
        let english = MovieChoice(language: .original("en"))
        let dubbed = MovieChoice(language: .audio("en"))
        let files: [[String: Any]] = [["fileId": 1, "audioTracks": [["language": "eng"]]]]
        let movie = try detail(files)
        XCTAssertTrue(english.matches(try item("a", ["originalLanguage": "en-GB"])))
        XCTAssertFalse(english.matches(try item("a", ["originalLanguage": "fr"])))
        XCTAssertNil(english.version(in: movie, catalogueLanguage: "fr"))
        XCTAssertNil(english.version(in: movie))
        XCTAssertNotNil(english.version(in: movie, catalogueLanguage: "eng"))
        XCTAssertNotNil(dubbed.version(in: movie, catalogueLanguage: "fr"))
        XCTAssertNil(dubbed.version(in: try detail([["fileId": 1]]), catalogueLanguage: "en"))
        XCTAssertNil(MovieChoice(language: .audio("ja")).version(in: movie))
    }

    func testLimitIncludesBoundaryAndExcludesUnknownRuntime() throws {
        let choice = MovieChoice(maxMinutes: 90)
        XCTAssertTrue(choice.matches(try item("a", ["runtime": 90])))
        for minutes in [0, -1, 91] {
            XCTAssertFalse(choice.matches(try item("a", ["runtime": minutes])))
        }
        XCTAssertFalse(choice.matches(try item()))
        XCTAssertTrue(MovieChoice().matches(try item()))
    }

    func testSourceAndGenreCannotOverrideEligibility() throws {
        let choice = MovieChoice(genre: "Comedy", unwatched: true, mediaType: .movie)
        let played = ["played": true, "isFavorite": true, "inWatchlist": true]
        XCTAssertTrue(choice.matches(try item("a", ["genres": ["Drama", "Comedy"]])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Comedy"], "userState": played])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Dark Comedy"]])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Comedy"], "type": "series"])))
        XCTAssertFalse(choice.matches(try item("a", ["genres": ["Comedy"], "status": "missing"])))
    }

    func testMixedSearchRequiresAnEpisodeFromTheSelectedSeries() throws {
        let choice = MovieChoice(maxMinutes: 30, unwatched: true, language: .audio("en"))
        let row = try item("a", ["type": "series", "runtime": 120])
        XCTAssertTrue(choice.matches(row))
        XCTAssertFalse(MovieChoice(mediaType: .movie).matches(row))
        XCTAssertFalse(MovieChoice(mediaType: .series).matches(try item()))
        XCTAssertFalse(choice.matches(try item("b", ["type": "episode", "runtime": 15])))
        let parent = try detail([], fields: ["type": "series", "runtime": 120])
        func episode(seconds: Int = 1800, series: String = "a", played: Bool = false,
                     language: String = "eng", status: String? = nil) throws -> ItemDetail {
            try detail([["fileId": 9, "duration": seconds, "audioTracks": [["language": language]]]],
                       user: ["played": played], status: status,
                       fields: ["type": "episode", "contentId": "b", "seriesId": series])
        }
        XCTAssertNil(choice.version(in: parent))
        XCTAssertEqual(choice.version(in: parent, episode: try episode(), catalogueItem: row)?.fileId, 9)
        XCTAssertNil(choice.version(in: parent, episode: try episode(seconds: 1801)))
        XCTAssertNil(choice.version(in: parent, episode: try episode(series: "other")))
        XCTAssertNil(choice.version(in: parent, episode: try episode(played: true)))
        XCTAssertNil(choice.version(in: parent, episode: try episode(language: "fr")))
        XCTAssertNil(choice.version(in: parent, episode: try episode(status: "missing")))
        XCTAssertNil(choice.version(in: try detail([], status: "missing", fields: ["type": "series"]),
                                    episode: try episode()))
    }

    func testOnlyKnownBrandsAndMatchingProfileIDsAreUsed() throws {
        var brands = MovieChoice.Brands()
        brands.include(studios: ["Unlisted", "Pixar", "Pixar Animation Studios", "HBO Max"],
                       networks: ["HBO", "Unknown"], cached: ["a24": ["cached"], "other": ["x"]])
        XCTAssertEqual(brands.labels(.studio), ["A24", "Pixar"])
        XCTAssertEqual(brands.labels(.network), ["HBO"])
        XCTAssertEqual(brands.studioTags["pixar"], ["Pixar", "Pixar Animation Studios"])
        let native = MovieChoice(network: "HBO")
        XCTAssertNotNil(native.version(in: try detail([["fileId": 1]], fields: ["studios": ["HBO Max"]])))
        var cached = MovieChoice(studio: "A24")
        cached.studioMatches = ["cached"]
        XCTAssertNil(cached.version(in: try detail([["fileId": 1]])))
        XCTAssertNotNil(cached.version(in: try detail([["fileId": 1]], fields: ["contentId": "cached"])))
    }

    func testStudioAndNetworkNeedParentEvidence() throws {
        let choice = MovieChoice(mediaType: .series, studio: "Pixar", network: "HBO")
        let row = try item("a", ["type": "series", "studios": ["Pixar"]])
        let parent = try detail([], fields: ["type": "series", "networks": ["HBO"]])
        let episode = try detail([["fileId": 9]], fields: ["type": "episode", "contentId": "b", "seriesId": "a"])
        XCTAssertTrue(choice.matches(row))
        XCTAssertFalse(choice.matches(try item("a", ["type": "series", "networks": ["Other"]])))
        XCTAssertNil(choice.version(in: parent, episode: episode))
        XCTAssertNotNil(choice.version(in: parent, episode: episode, catalogueItem: row))
        let conflicting = try detail([], fields: ["type": "series", "studios": ["Other"], "networks": ["HBO"]])
        XCTAssertNil(choice.version(in: conflicting, episode: episode, catalogueItem: row))
        let movie = MovieChoice(studio: "Pixar")
        XCTAssertNil(movie.version(in: try detail([["fileId": 1]])))
        XCTAssertNotNil(movie.version(in: try detail([["fileId": 1]], fields: ["studios": ["Pixar"]])))
    }

    func testAnotherSkipsDuplicateIDsAcrossPagesAndStops() throws {
        var choice = MovieChoice()
        XCTAssertNil(choice.take(from: []))
        XCTAssertEqual(choice.take(from: [try item()])?.contentId, "a")
        let page = try [item("a", ["runtime": 95]), item("b"), item("b")]
        XCTAssertEqual(choice.take(from: page)?.contentId, "b")
        XCTAssertNil(choice.take(from: page))
    }

    func testSelectedEditionMustFitDownToTheSecond() throws {
        let choice = MovieChoice(maxMinutes: 90)
        let versions = [["fileId": 1, "duration": 5400], ["fileId": 2, "duration": 5401]]
        let short = try detail(versions, user: ["lastFileId": 1, "positionSeconds": 100])
        let long = try detail(versions, user: ["lastFileId": 2, "positionSeconds": 100])
        XCTAssertEqual(choice.version(in: short)?.fileId, 1)
        XCTAssertNil(choice.version(in: long))
        XCTAssertEqual(MovieChoice().version(in: long)?.fileId, 2)
        XCTAssertNil(choice.version(in: try detail([["fileId": 1]])))
        XCTAssertNil(MovieChoice().version(in: try detail([])))
        XCTAssertNil(MovieChoice(unwatched: true).version(in: try detail(versions, user: ["played": true])))
    }

    func testWatchRequestCannotSubstituteAnotherFileOrExtendTheLimit() throws {
        let limit = MoviePlaybackLimit(contentId: "a", fileId: 1, minutes: 90)
        let versions = try XCTUnwrap(detail([
            ["fileId": 1, "duration": 5400], ["fileId": 2, "duration": 5300],
            ["fileId": 1, "duration": 5401], ["fileId": 1],
        ]).versions)
        XCTAssertTrue(limit.allows(contentId: "a", version: versions[0]))
        XCTAssertFalse(limit.allows(contentId: "b", version: versions[0]))
        for file in versions.dropFirst() {
            XCTAssertFalse(limit.allows(contentId: "a", version: file))
        }
    }
}
