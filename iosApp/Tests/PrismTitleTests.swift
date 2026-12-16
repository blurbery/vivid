// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import GroupActivities
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Prism's canonical title: what `sanitised()` lets through, when two
/// titles count as the same content, and what the SharePlay activity and
/// the wire messages hold once encoded. Nothing about a server may ever be
/// part of them.
final class PrismTitleTests: XCTestCase {
    // MARK: Fixtures

    private func movie(
        tmdbId: String? = nil, imdbId: String? = nil, tvdbId: String? = nil,
        title: String = "Heat", year: Int? = nil, durationSeconds: Double? = nil
    ) -> PrismTitle {
        PrismTitle(
            mediaType: .movie, tmdbId: tmdbId, imdbId: imdbId, tvdbId: tvdbId,
            title: title, year: year, durationSeconds: durationSeconds
        )
    }

    private func episode(
        tmdbId: String? = nil, imdbId: String? = nil, tvdbId: String? = nil,
        season: Int? = 5, number: Int? = 14,
        title: String = "Ozymandias", seriesTitle: String? = "Breaking Bad",
        year: Int? = nil, durationSeconds: Double? = nil
    ) -> PrismTitle {
        PrismTitle(
            mediaType: .episode, tmdbId: tmdbId, imdbId: imdbId, tvdbId: tvdbId,
            seasonNumber: season, episodeNumber: number,
            title: title, seriesTitle: seriesTitle, year: year, durationSeconds: durationSeconds
        )
    }

    /// An episode with every field filled in, so every key is encoded.
    private func fullEpisode(title: String = "Ozymandias", seriesTitle: String = "Breaking Bad") -> PrismTitle {
        PrismTitle(
            mediaType: .episode, tmdbId: "1396", imdbId: "TT0903747", tvdbId: "81189",
            seasonNumber: 5, episodeNumber: 14,
            title: title, seriesTitle: seriesTitle, year: 2008, durationSeconds: 2_850
        )
    }

    // MARK: sanitised(): provider IDs

    func testSanitisedKeepsNumericTMDbAndTVDbIDs() {
        let title = movie(tmdbId: "949", tvdbId: "81189").sanitised()
        XCTAssertEqual(title.tmdbId, "949")
        XCTAssertEqual(title.tvdbId, "81189")
    }

    func testSanitisedTrimsWhitespaceAroundNumericIDs() {
        let title = movie(tmdbId: "  27205 ", tvdbId: "\n81189\t").sanitised()
        XCTAssertEqual(title.tmdbId, "27205")
        XCTAssertEqual(title.tvdbId, "81189")
    }

    func testSanitisedKeepsNumericIDsUpToTwelveDigits() {
        let twelve = String(repeating: "9", count: 12)
        let thirteen = String(repeating: "9", count: 13)
        XCTAssertEqual(movie(tmdbId: twelve, tvdbId: twelve).sanitised().tmdbId, twelve)
        XCTAssertEqual(movie(tmdbId: twelve, tvdbId: twelve).sanitised().tvdbId, twelve)
        XCTAssertNil(movie(tmdbId: thirteen).sanitised().tmdbId)
        XCTAssertNil(movie(tvdbId: thirteen).sanitised().tvdbId)
        // Leading zeros are still digits.
        // Leading zeros are dropped, so "007" and "7" are one ID.
        XCTAssertEqual(movie(tmdbId: "007").sanitised().tmdbId, "7")
    }

    func testSanitisedDropsInvalidNumericIDs() {
        let invalid = [
            "", " ", "0", "000", "12a", "abc", "-5", "+5", "1.5", "12 34", "tt0113277",
            "949/../../etc", "949?api_key=1", "１２３", "١٢٣", "0x1F",
        ]
        for value in invalid {
            XCTAssertNil(movie(tmdbId: value).sanitised().tmdbId, "TMDb ID \"\(value)\" should be dropped")
            XCTAssertNil(movie(tvdbId: value).sanitised().tvdbId, "TVDb ID \"\(value)\" should be dropped")
        }
    }

    func testSanitisedLowercasesIMDbIDs() {
        XCTAssertEqual(movie(imdbId: "TT0113277").sanitised().imdbId, "tt0113277")
        XCTAssertEqual(movie(imdbId: "Tt1375666").sanitised().imdbId, "tt1375666")
        XCTAssertEqual(movie(imdbId: " tt0903747\n").sanitised().imdbId, "tt0903747")
    }

    func testSanitisedKeepsIMDbIDsWithFiveToTenDigits() {
        XCTAssertEqual(movie(imdbId: "tt12345").sanitised().imdbId, "tt12345")
        XCTAssertEqual(movie(imdbId: "tt1234567890").sanitised().imdbId, "tt1234567890")
        XCTAssertNil(movie(imdbId: "tt1234").sanitised().imdbId)
        XCTAssertNil(movie(imdbId: "tt12345678901").sanitised().imdbId)
    }

    func testSanitisedDropsInvalidIMDbIDs() {
        let invalid = [
            "", "tt", "0113277", "nm0000134", "tt01132a7", "tt 0113277", "tt0113277/x",
            "tt-113277", "ttt0113277", "tt０１１３２７７", "https://www.imdb.com/title/tt0113277",
        ]
        for value in invalid {
            XCTAssertNil(movie(imdbId: value).sanitised().imdbId, "IMDb ID \"\(value)\" should be dropped")
        }
    }

    func testAnInvalidIDDoesNotTakeTheValidOnesWithIt() {
        let title = movie(tmdbId: "949", imdbId: "bogus", tvdbId: "x", title: "Heat", year: 1995).sanitised()
        XCTAssertEqual(title.tmdbId, "949")
        XCTAssertNil(title.imdbId)
        XCTAssertNil(title.tvdbId)
        XCTAssertEqual(title.title, "Heat")
        XCTAssertEqual(title.year, 1995)
    }

    // MARK: sanitised(): numbers

    func testSanitisedKeepsYearsFrom1870To2200() {
        XCTAssertEqual(movie(year: 1870).sanitised().year, 1870)
        XCTAssertEqual(movie(year: 1995).sanitised().year, 1995)
        XCTAssertEqual(movie(year: 2200).sanitised().year, 2200)
        XCTAssertNil(movie(year: 1869).sanitised().year)
        XCTAssertNil(movie(year: 2201).sanitised().year)
        XCTAssertNil(movie(year: 0).sanitised().year)
        XCTAssertNil(movie(year: -1995).sanitised().year)
        XCTAssertNil(movie(year: Int.max).sanitised().year)
        XCTAssertNil(movie(year: nil).sanitised().year)
    }

    func testSanitisedKeepsDurationsBetweenZeroAndADay() {
        // Whole seconds are shared, so a fraction never singles out a file.
        XCTAssertEqual(movie(durationSeconds: 0.5).sanitised().durationSeconds, 1)
        XCTAssertEqual(movie(durationSeconds: 10_200.4).sanitised().durationSeconds, 10_200)
        XCTAssertEqual(movie(durationSeconds: 10_200).sanitised().durationSeconds, 10_200)
        XCTAssertEqual(movie(durationSeconds: 86_399).sanitised().durationSeconds, 86_399)
        XCTAssertNil(movie(durationSeconds: 0).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: -1).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: 86_400).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: 1_000_000).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: .nan).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: .infinity).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: -.infinity).sanitised().durationSeconds)
        XCTAssertNil(movie(durationSeconds: nil).sanitised().durationSeconds)
    }

    func testEpisodesKeepTheirSeasonAndEpisodeNumbers() {
        let title = episode(season: 5, number: 14).sanitised()
        XCTAssertEqual(title.mediaType, .episode)
        XCTAssertEqual(title.seasonNumber, 5)
        XCTAssertEqual(title.episodeNumber, 14)
        XCTAssertEqual(title.seriesTitle, "Breaking Bad")
        XCTAssertEqual(title.title, "Ozymandias")
    }

    func testEpisodeNumbersAreBounded() {
        // Season 0 is a server's Specials, and it is kept.
        let specials = episode(season: 0, number: 0).sanitised()
        XCTAssertEqual(specials.seasonNumber, 0)
        XCTAssertEqual(specials.episodeNumber, 0)

        let highest = episode(season: 10_000, number: 100_000).sanitised()
        XCTAssertEqual(highest.seasonNumber, 10_000)
        XCTAssertEqual(highest.episodeNumber, 100_000)

        let tooHigh = episode(season: 10_001, number: 100_001).sanitised()
        XCTAssertNil(tooHigh.seasonNumber)
        XCTAssertNil(tooHigh.episodeNumber)

        let negative = episode(season: -1, number: -1).sanitised()
        XCTAssertNil(negative.seasonNumber)
        XCTAssertNil(negative.episodeNumber)

        // One bad number leaves the other alone.
        let mixed = episode(season: 2, number: -7).sanitised()
        XCTAssertEqual(mixed.seasonNumber, 2)
        XCTAssertNil(mixed.episodeNumber)
    }

    func testMoviesDropSeasonEpisodeAndSeriesTitle() {
        let title = PrismTitle(
            mediaType: .movie, tmdbId: "949", seasonNumber: 3, episodeNumber: 9,
            title: "Heat", seriesTitle: "Not A Series", year: 1995
        ).sanitised()
        XCTAssertEqual(title.mediaType, .movie)
        XCTAssertNil(title.seasonNumber)
        XCTAssertNil(title.episodeNumber)
        XCTAssertNil(title.seriesTitle)
        XCTAssertEqual(title.title, "Heat")
        XCTAssertEqual(title.tmdbId, "949")
    }

    // MARK: sanitised(): text

    func testSanitisedStripsControlCharacters() {
        XCTAssertEqual(movie(title: "He\u{0}at\u{7}").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "\u{1B}[31mHeat\u{7F}").sanitised().title, "[31mHeat")
        XCTAssertEqual(movie(title: "Heat\r\n").sanitised().title, "Heat")
        // Format characters such as a right-to-left override count too.
        XCTAssertEqual(movie(title: "He\u{202E}at\u{200B}").sanitised().title, "Heat")
        XCTAssertEqual(
            episode(seriesTitle: "Breaking\u{0} Bad\u{1F}").sanitised().seriesTitle,
            "Breaking Bad"
        )
    }

    func testSanitisedTrimsSurroundingWhitespace() {
        XCTAssertEqual(movie(title: "   Heat  ").sanitised().title, "Heat")
        XCTAssertEqual(episode(seriesTitle: "  Breaking Bad ").sanitised().seriesTitle, "Breaking Bad")
    }

    func testAnEmptyTitleStaysEmptyAndAnEmptySeriesTitleBecomesNil() {
        XCTAssertEqual(movie(title: "").sanitised().title, "")
        XCTAssertEqual(movie(title: " \n\t ").sanitised().title, "")
        XCTAssertEqual(movie(title: "\u{0}\u{1}").sanitised().title, "")
        XCTAssertNil(episode(seriesTitle: "   ").sanitised().seriesTitle)
        XCTAssertNil(episode(seriesTitle: nil).sanitised().seriesTitle)
    }

    func testSanitisedStripsEverythingFromASchemeSeparatorOnward() {
        XCTAssertEqual(movie(title: "Heat ://evil.example/x").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "://evil.example/x").sanitised().title, "")
        XCTAssertNil(episode(seriesTitle: "://evil.example/x").sanitised().seriesTitle)
        XCTAssertEqual(
            episode(seriesTitle: "Breaking Bad ://10.0.0.2:8096/Items/42").sanitised().seriesTitle,
            "Breaking Bad"
        )
    }

    func testSanitisedStripsTheSchemeOfALinkToo() {
        XCTAssertEqual(movie(title: "Heat https://evil.example/x?token=1").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "Heat HTTP://10.0.0.2:8096/Items/42").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "Heat svn+ssh://host/x").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "Heat x-vivid.app://open").sanitised().title, "Heat")
        XCTAssertEqual(
            episode(seriesTitle: "Breaking Bad smb://nas/tv").sanitised().seriesTitle,
            "Breaking Bad"
        )
        // A title that is only a link leaves nothing behind.
        XCTAssertEqual(movie(title: "https://evil.example/x?token=1").sanitised().title, "")
        XCTAssertNil(episode(seriesTitle: "https://evil.example/x").sanitised().seriesTitle)
        // Whatever stands right before "://" is the link's scheme.
        XCTAssertEqual(movie(title: "Heat://evil.example/x").sanitised().title, "")
    }

    func testOrdinaryPunctuationInATitleIsKept() {
        for title in ["Mission: Impossible", "Face/Off", "Se7en", "8½", "Dr. Strangelove", "AC/DC: Let There Be Rock"] {
            XCTAssertEqual(movie(title: title).sanitised().title, title)
        }
    }

    func testAControlCharacterCannotHideASchemeSeparator() {
        // Control characters go first, so "://" split by one is still found.
        XCTAssertEqual(movie(title: "Heat https:\u{0}//evil.example/x").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "Heat https:/\u{200B}/evil.example/x").sanitised().title, "Heat")
        XCTAssertEqual(movie(title: "Heat ht\u{0}tps://evil.example/x").sanitised().title, "Heat")
    }

    func testSanitisedCapsTitlesAtTwoHundredCharacters() {
        XCTAssertEqual(PrismTitle.maximumTitleLength, 200)

        let exact = String(repeating: "a", count: 200)
        XCTAssertEqual(movie(title: exact).sanitised().title, exact)

        let long = String(repeating: "a", count: 200) + String(repeating: "b", count: 50)
        let capped = movie(title: long).sanitised().title
        XCTAssertEqual(capped.count, 200)
        XCTAssertEqual(capped, exact)

        let series = episode(seriesTitle: String(repeating: "é", count: 500)).sanitised().seriesTitle
        XCTAssertEqual(series?.count, 200)
    }

    func testSanitisedIsStableOnceApplied() {
        let titles = [
            fullEpisode(),
            fullEpisode(title: "Ozymandias https://evil.example/x?token=1"),
            movie(tmdbId: " 949 ", imdbId: "TT0113277", tvdbId: "x", title: " He\u{0}at ", year: 3000, durationSeconds: -4),
            movie(title: String(repeating: "a", count: 400)),
        ]
        for title in titles {
            let once = title.sanitised()
            XCTAssertEqual(once.sanitised(), once)
        }
    }

    func testACappedTitleIsStillTrimmedAndStable() {
        // The 200-character cut falls just after a space. Both ends of a
        // session sanitise, so what one sends must be what the other keeps.
        let long = String(repeating: "word ", count: 80)
        let capped = movie(title: long).sanitised()
        XCTAssertLessThanOrEqual(capped.title.count, 200)
        XCTAssertEqual(capped.title, capped.title.trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertEqual(capped.sanitised(), capped)
    }

    func testSanitisedLeavesAWellFormedTitleUnchanged() {
        let title = PrismTitle(
            mediaType: .episode, tmdbId: "1396", imdbId: "tt0903747", tvdbId: "81189",
            seasonNumber: 5, episodeNumber: 14, title: "Ozymandias", seriesTitle: "Breaking Bad",
            year: 2008, durationSeconds: 2_850
        )
        XCTAssertEqual(title.sanitised(), title)
    }

    // MARK: isResolvable

    func testAMovieIsResolvableByAnyProviderIDOrByItsTitle() {
        XCTAssertTrue(movie(tmdbId: "949", title: "").isResolvable)
        XCTAssertTrue(movie(imdbId: "tt0113277", title: "").isResolvable)
        XCTAssertTrue(movie(tvdbId: "81189", title: "").isResolvable)
        XCTAssertTrue(movie(title: "Heat").isResolvable)
        XCTAssertFalse(movie(title: "").isResolvable)
    }

    func testAMovieWithNothingValidLeftAfterSanitisingIsNotResolvable() {
        let title = movie(tmdbId: "0", imdbId: "nm1", tvdbId: "abc", title: " \u{0} ").sanitised()
        XCTAssertFalse(title.isResolvable)
    }

    func testAnEpisodeNeedsItsSeasonAndEpisodeNumbers() {
        XCTAssertTrue(episode(tmdbId: "1396", season: 5, number: 14).isResolvable)
        XCTAssertFalse(episode(tmdbId: "1396", season: nil, number: 14).isResolvable)
        XCTAssertFalse(episode(tmdbId: "1396", season: 5, number: nil).isResolvable)
        XCTAssertFalse(episode(tmdbId: "1396", season: nil, number: nil).isResolvable)
        // Numbers thrown out by sanitising leave nothing to look up.
        XCTAssertFalse(episode(tmdbId: "1396", season: -1, number: 14).sanitised().isResolvable)
    }

    func testAnEpisodeIsIdentifiedByItsSeriesNotItsOwnTitle() {
        XCTAssertTrue(episode(season: 1, number: 1, title: "", seriesTitle: "Breaking Bad").isResolvable)
        XCTAssertTrue(episode(imdbId: "tt0903747", season: 1, number: 1, title: "", seriesTitle: nil).isResolvable)
        // "Pilot" alone names hundreds of episodes and no series.
        XCTAssertFalse(episode(season: 1, number: 1, title: "Pilot", seriesTitle: nil).isResolvable)
        XCTAssertFalse(episode(season: 1, number: 1, title: "Pilot", seriesTitle: "").isResolvable)
    }

    // MARK: isSameContent

    func testASharedIDDecidesWhateverTheTitlesSay() {
        let lhs = movie(tmdbId: "101", title: "Léon", year: 1994)
        let rhs = movie(tmdbId: "101", title: "The Professional", year: 1995)
        XCTAssertTrue(lhs.isSameContent(as: rhs))
        XCTAssertTrue(rhs.isSameContent(as: lhs))

        XCTAssertTrue(
            movie(imdbId: "tt0110413", title: "Léon").isSameContent(as: movie(imdbId: "tt0110413", title: "Leon: The Professional"))
        )
        XCTAssertTrue(
            movie(tvdbId: "234", title: "A", year: 1950).isSameContent(as: movie(tvdbId: "234", title: "B", year: 2020))
        )
    }

    func testOneSharedIDIsEnoughWhenTheOthersAreOnlyKnownToOneSide() {
        // Silo may hold only a TMDb ID where Emby or Jellyfin hold all three.
        let silo = movie(tmdbId: "949", title: "Heat", year: 1995)
        let emby = movie(tmdbId: "949", imdbId: "tt0113277", tvdbId: "1234", title: "Heat (1995)", year: 1995)
        XCTAssertTrue(silo.isSameContent(as: emby))
        XCTAssertTrue(emby.isSameContent(as: silo))
    }

    func testAConflictingIDRejectsEvenWithTheSameTitleAndYear() {
        let original = movie(tmdbId: "1091", title: "The Thing", year: 1982)
        let remake = movie(tmdbId: "60935", title: "The Thing", year: 1982)
        XCTAssertFalse(original.isSameContent(as: remake))
        XCTAssertFalse(remake.isSameContent(as: original))
    }

    func testAConflictingIDRejectsEvenWhenAnotherIDIsShared() {
        let lhs = movie(tmdbId: "949", imdbId: "tt0113277", title: "Heat")
        let rhs = movie(tmdbId: "949", imdbId: "tt9999999", title: "Heat")
        XCTAssertFalse(lhs.isSameContent(as: rhs))
        XCTAssertFalse(rhs.isSameContent(as: lhs))

        let tvdbConflict = movie(imdbId: "tt0113277", tvdbId: "1", title: "Heat")
        XCTAssertFalse(tvdbConflict.isSameContent(as: movie(imdbId: "tt0113277", tvdbId: "2", title: "Heat")))
    }

    func testDifferentMediaTypesAreNeverTheSame() {
        let asMovie = movie(tmdbId: "1396", title: "Breaking Bad")
        let asEpisode = episode(tmdbId: "1396", title: "Breaking Bad", seriesTitle: "Breaking Bad")
        XCTAssertFalse(asMovie.isSameContent(as: asEpisode))
        XCTAssertFalse(asEpisode.isSameContent(as: asMovie))
    }

    func testWithoutASharedIDTheTitleAndYearDecide() {
        // Each side knows the movie by a different kind of ID.
        let lhs = movie(tmdbId: "949", title: "Heat", year: 1995)
        let rhs = movie(imdbId: "tt0113277", title: "Heat", year: 1995)
        XCTAssertTrue(lhs.isSameContent(as: rhs))
        XCTAssertTrue(rhs.isSameContent(as: lhs))

        XCTAssertTrue(movie(title: "Heat", year: 1995).isSameContent(as: movie(title: "Heat", year: 1995)))
        XCTAssertFalse(movie(title: "Heat", year: 1995).isSameContent(as: movie(title: "Ronin", year: 1995)))
    }

    func testTheTitleFallbackIgnoresCaseAccentsPunctuationAndAmpersands() {
        XCTAssertTrue(movie(title: "Fast & Furious").isSameContent(as: movie(title: "fast and furious")))
        XCTAssertTrue(movie(title: "Amélie").isSameContent(as: movie(title: "AMELIE")))
        XCTAssertTrue(
            movie(title: "Spider-Man: No Way Home").isSameContent(as: movie(title: "Spider Man No Way Home"))
        )
        XCTAssertTrue(movie(title: "WALL·E").isSameContent(as: movie(title: "Wall-E")))
        XCTAssertTrue(movie(title: "  Se7en ").isSameContent(as: movie(title: "se7en")))
        XCTAssertFalse(movie(title: "Alien").isSameContent(as: movie(title: "Aliens")))
    }

    func testTheTitleFallbackAllowsTheYearToBeOffByOne() {
        let shared = movie(title: "Heat", year: 1995)
        XCTAssertTrue(shared.isSameContent(as: movie(title: "Heat", year: 1996)))
        XCTAssertTrue(shared.isSameContent(as: movie(title: "Heat", year: 1994)))
        XCTAssertFalse(shared.isSameContent(as: movie(title: "Heat", year: 1997)))
        XCTAssertFalse(shared.isSameContent(as: movie(title: "Heat", year: 1993)))
        XCTAssertFalse(shared.isSameContent(as: movie(title: "Heat", year: 1972)))
    }

    func testTheTitleFallbackAcceptsAMissingYear() {
        XCTAssertTrue(movie(title: "Heat", year: 1995).isSameContent(as: movie(title: "Heat", year: nil)))
        XCTAssertTrue(movie(title: "Heat", year: nil).isSameContent(as: movie(title: "Heat", year: 1995)))
        XCTAssertTrue(movie(title: "Heat", year: nil).isSameContent(as: movie(title: "Heat", year: nil)))
    }

    func testEmptyTitlesNeverMatchByName() {
        XCTAssertFalse(movie(title: "").isSameContent(as: movie(title: "")))
        XCTAssertFalse(movie(title: "", year: 1995).isSameContent(as: movie(title: "", year: 1995)))
        // Punctuation only folds to nothing on both sides; a shared ID still decides.
        XCTAssertTrue(movie(tmdbId: "5", title: "").isSameContent(as: movie(tmdbId: "5", title: "")))
    }

    func testEpisodesNeedTheSameSeasonAndEpisode() {
        let shared = episode(tmdbId: "1396", season: 5, number: 14)
        XCTAssertTrue(shared.isSameContent(as: episode(tmdbId: "1396", season: 5, number: 14)))
        XCTAssertFalse(shared.isSameContent(as: episode(tmdbId: "1396", season: 5, number: 15)))
        XCTAssertFalse(shared.isSameContent(as: episode(tmdbId: "1396", season: 4, number: 14)))
        XCTAssertFalse(shared.isSameContent(as: episode(tmdbId: "1396", season: nil, number: 14)))
        XCTAssertFalse(shared.isSameContent(as: episode(tmdbId: "1396", season: 5, number: nil)))
    }

    func testEpisodesWithoutASharedIDMatchByTheirSeriesTitle() {
        let lhs = episode(tmdbId: "1396", title: "Ozymandias", seriesTitle: "Breaking Bad", year: 2008)
        let rhs = episode(tvdbId: "81189", title: "Episode 14", seriesTitle: "breaking bad", year: 2008)
        XCTAssertTrue(lhs.isSameContent(as: rhs))
        XCTAssertTrue(rhs.isSameContent(as: lhs))

        // The same episode title in another series is another episode.
        let pilot = episode(season: 1, number: 1, title: "Pilot", seriesTitle: "Breaking Bad")
        let otherPilot = episode(season: 1, number: 1, title: "Pilot", seriesTitle: "Lost")
        XCTAssertFalse(pilot.isSameContent(as: otherPilot))

        // Without a series title there is nothing to compare by name.
        let unnamed = episode(season: 1, number: 1, title: "Pilot", seriesTitle: nil)
        XCTAssertFalse(unnamed.isSameContent(as: unnamed))
    }

    func testEpisodeSeriesYearsMayBeOffByOne() {
        let shared = episode(seriesTitle: "The Office", year: 2005)
        XCTAssertTrue(shared.isSameContent(as: episode(seriesTitle: "The Office", year: 2006)))
        // The UK original is another series.
        XCTAssertFalse(shared.isSameContent(as: episode(seriesTitle: "The Office", year: 2001)))
    }

    // MARK: normalisedName

    func testNormalisedNameFoldsCaseAccentsPunctuationAndSpacing() {
        XCTAssertEqual(PrismTitle.normalisedName("Heat"), "heat")
        XCTAssertEqual(PrismTitle.normalisedName("Amélie"), "amelie")
        XCTAssertEqual(PrismTitle.normalisedName("WALL·E"), "walle")
        XCTAssertEqual(
            PrismTitle.normalisedName("  The Lord of the Rings:   The Two Towers "),
            "thelordoftheringsthetwotowers"
        )
        XCTAssertEqual(PrismTitle.normalisedName("Se7en"), "se7en")
        XCTAssertEqual(PrismTitle.normalisedName("2001: A Space Odyssey"), "2001aspaceodyssey")
    }

    func testNormalisedNameReadsAnAmpersandAsAnd() {
        XCTAssertEqual(PrismTitle.normalisedName("Fast & Furious"), "fastandfurious")
        XCTAssertEqual(PrismTitle.normalisedName("Fast&Furious"), "fastandfurious")
        XCTAssertEqual(
            PrismTitle.normalisedName("Fast & Furious"),
            PrismTitle.normalisedName("Fast and Furious")
        )
        XCTAssertEqual(
            PrismTitle.normalisedName("Love, Death & Robots"),
            PrismTitle.normalisedName("LOVE DEATH AND ROBOTS")
        )
    }

    func testNormalisedNameFoldsFullWidthCharacters() {
        XCTAssertEqual(PrismTitle.normalisedName("ＨＥＡＴ"), PrismTitle.normalisedName("heat"))
    }

    func testNormalisedNameOfNothingIsEmpty() {
        XCTAssertEqual(PrismTitle.normalisedName(""), "")
        XCTAssertEqual(PrismTitle.normalisedName("  "), "")
        XCTAssertEqual(PrismTitle.normalisedName("?!... -"), "")
    }

    func testNormalisedNameKeepsDifferentTitlesApart() {
        XCTAssertNotEqual(PrismTitle.normalisedName("Alien"), PrismTitle.normalisedName("Aliens"))
        XCTAssertNotEqual(PrismTitle.normalisedName("Rocky"), PrismTitle.normalisedName("Rocky II"))
        XCTAssertNotEqual(PrismTitle.normalisedName("Rocky 2"), PrismTitle.normalisedName("Rocky 3"))
    }

    // MARK: PrismTitle Codable

    func testTitleSurvivesACodableRoundTrip() throws {
        let titles = [
            fullEpisode().sanitised(),
            movie(tmdbId: "949", imdbId: "tt0113277", title: "Heat", year: 1995, durationSeconds: 10_200.5),
            movie(title: "Heat"),
        ]
        for title in titles {
            let data = try JSONEncoder().encode(title)
            XCTAssertEqual(try JSONDecoder().decode(PrismTitle.self, from: data), title)
        }
    }

    func testMediaTypeEncodesAsItsName() throws {
        let data = try JSONEncoder().encode(movie(title: "Heat"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["mediaType"] as? String, "movie")
        XCTAssertEqual(PrismTitle.MediaType.episode.rawValue, "episode")
    }

    // MARK: PrismActivity

    func testActivityIdentifier() {
        XCTAssertEqual(PrismActivity.activityIdentifier, "com.blurbery.vivid.prism")
    }

    func testActivitySanitisesItsTitle() {
        let raw = PrismTitle(
            mediaType: .movie, tmdbId: " 949 ", imdbId: "TT0113277", tvdbId: "not-a-number",
            seasonNumber: 2, episodeNumber: 3,
            title: "He\u{0}at ://evil.example/x?token=1", seriesTitle: "Nope",
            year: 12, durationSeconds: -1
        )
        let activity = PrismActivity(title: raw)
        XCTAssertEqual(activity.title, raw.sanitised())
        XCTAssertEqual(activity.title.tmdbId, "949")
        XCTAssertEqual(activity.title.imdbId, "tt0113277")
        XCTAssertNil(activity.title.tvdbId)
        XCTAssertNil(activity.title.seasonNumber)
        XCTAssertNil(activity.title.episodeNumber)
        XCTAssertNil(activity.title.seriesTitle)
        XCTAssertNil(activity.title.year)
        XCTAssertNil(activity.title.durationSeconds)
        XCTAssertEqual(activity.title.title, "Heat")
    }

    func testActivityKeepsTheSessionIDItIsGiven() throws {
        let sessionID = try XCTUnwrap(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        let activity = PrismActivity(title: movie(tmdbId: "949"), sessionID: sessionID)
        XCTAssertEqual(activity.sessionID, sessionID)
    }

    func testEachNewActivityGetsItsOwnSessionID() {
        let title = movie(tmdbId: "949", title: "Heat", year: 1995)
        let first = PrismActivity(title: title)
        let second = PrismActivity(title: title)
        XCTAssertNotEqual(first.sessionID, second.sessionID)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first.title, second.title)
    }

    func testActivitySurvivesACodableRoundTrip() throws {
        let sessionID = try XCTUnwrap(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        let activities = [
            PrismActivity(title: fullEpisode(), sessionID: sessionID),
            PrismActivity(title: movie(tmdbId: "949", title: "Heat", year: 1995, durationSeconds: 10_200)),
        ]
        for activity in activities {
            let data = try JSONEncoder().encode(activity)
            let decoded = try JSONDecoder().decode(PrismActivity.self, from: data)
            XCTAssertEqual(decoded, activity)
            XCTAssertEqual(decoded.sessionID, activity.sessionID)
            XCTAssertEqual(decoded.title, activity.title)
        }
    }

    // MARK: Wire messages

    func testWireMessagesSurviveACodableRoundTrip() throws {
        let state = PrismPlaybackState(
            revision: PrismRevision(counter: 42, origin: "peer-a"),
            title: fullEpisode().sanitised(), isPlaying: true,
            position: 1_234.5, anchorTime: 1_797_000_000.25, rate: 1.25
        )
        let messages = [
            PrismWireMessage(.hello),
            PrismWireMessage(.state(state)),
            PrismWireMessage(.ping(sentAt: 1_797_000_001.5)),
            PrismWireMessage(.pong(pingSentAt: 1, receivedAt: 2.5, repliedAt: 2.75)),
            PrismWireMessage(.hello, version: 9),
        ]
        for message in messages {
            let data = try JSONEncoder().encode(message)
            XCTAssertEqual(try JSONDecoder().decode(PrismWireMessage.self, from: data), message)
        }
    }

    func testWireMessagesCarryTheCurrentVersionByDefault() {
        XCTAssertEqual(PrismWireMessage.currentVersion, 1)
        XCTAssertEqual(PrismWireMessage(.hello).version, PrismWireMessage.currentVersion)
        XCTAssertEqual(PrismWireMessage(.hello, version: 3).version, 3)
    }

    // MARK: Privacy

    /// Everything `PrismTitle` may put on the wire, and nothing else.
    private static let titleKeys: Set<String> = [
        "mediaType", "tmdbId", "imdbId", "tvdbId", "seasonNumber", "episodeNumber",
        "title", "seriesTitle", "year", "durationSeconds",
    ]

    /// Text that would mean a server detail or a link got through.
    private static let forbiddenFragments = [
        "http", "://", "token", "api_key", "server", "contentId", "fileId", "userId", "password",
    ]

    private static let hostileText = "https://evil.example/x?token=1"

    /// JSON as a string, with keys sorted and slashes left alone so that
    /// "://" would show as itself rather than as "\/\/".
    private func encodedJSON<T: Encodable>(_ value: T) throws -> (text: String, keys: Set<String>) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        var keys: Set<String> = []
        collectKeys(try JSONSerialization.jsonObject(with: data), into: &keys)
        return (try XCTUnwrap(String(data: data, encoding: .utf8)), keys)
    }

    private func collectKeys(_ value: Any, into keys: inout Set<String>) {
        if let dictionary = value as? [String: Any] {
            for (key, nested) in dictionary {
                keys.insert(key)
                collectKeys(nested, into: &keys)
            }
        } else if let array = value as? [Any] {
            for nested in array {
                collectKeys(nested, into: &keys)
            }
        }
    }

    private func assertNothingPrivate(
        in text: String, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        for fragment in Self.forbiddenFragments {
            XCTAssertFalse(
                text.contains(fragment),
                "\(what) contains \"\(fragment)\": \(text)", file: file, line: line
            )
        }
        XCTAssertFalse(text.contains("evil"), "\(what) kept part of a link: \(text)", file: file, line: line)
    }

    func testEncodedActivityHoldsOnlyTheCanonicalTitleAndASessionID() throws {
        let hostile = fullEpisode(
            title: "Ozymandias \(Self.hostileText)",
            seriesTitle: "Breaking Bad \(Self.hostileText)"
        )
        let activity = PrismActivity(title: hostile)
        let (text, keys) = try encodedJSON(activity)

        XCTAssertEqual(keys, Self.titleKeys.union(["sessionID", "title"]))
        assertNothingPrivate(in: text, "The activity")
        XCTAssertTrue(text.contains("Ozymandias"))
        XCTAssertTrue(text.contains("Breaking Bad"))
    }

    func testEncodedActivityOfATitleThatIsOnlyALinkHoldsNoneOfIt() throws {
        let activity = PrismActivity(title: PrismTitle(
            mediaType: .movie, tmdbId: Self.hostileText, imdbId: Self.hostileText, tvdbId: Self.hostileText,
            title: Self.hostileText, seriesTitle: Self.hostileText
        ))
        let (text, keys) = try encodedJSON(activity)

        XCTAssertTrue(keys.isSubset(of: Self.titleKeys.union(["sessionID", "title"])), "Unexpected keys: \(keys)")
        assertNothingPrivate(in: text, "The activity")
    }

    func testEncodedStateMessageHoldsOnlyCanonicalKeys() throws {
        let hostile = fullEpisode(
            title: "Ozymandias \(Self.hostileText)",
            seriesTitle: "Breaking Bad \(Self.hostileText)"
        )
        let state = PrismPlaybackState(
            revision: PrismRevision(counter: 7, origin: "0F1E2D3C-peer"),
            title: hostile.sanitised(), isPlaying: true,
            position: 1_234.5, anchorTime: 1_797_000_000.5, rate: 1
        )
        let (text, keys) = try encodedJSON(PrismWireMessage(.state(state)))

        // "state" and "_0" are how Swift's synthesised coding writes the
        // `.state(PrismPlaybackState)` case: the case name, then its
        // unlabelled value.
        let envelope: Set<String> = [
            "version", "body", "state", "_0",
            "revision", "counter", "origin",
            "title", "isPlaying", "position", "anchorTime", "rate",
        ]
        XCTAssertEqual(keys, Self.titleKeys.union(envelope))
        assertNothingPrivate(in: text, "The state message")
    }

    func testEncodedClockAndHelloMessagesHoldOnlyTheirOwnKeys() throws {
        let hello = try encodedJSON(PrismWireMessage(.hello))
        XCTAssertEqual(hello.keys, ["version", "body", "hello"])
        assertNothingPrivate(in: hello.text, "Hello")

        let ping = try encodedJSON(PrismWireMessage(.ping(sentAt: 1_797_000_000.5)))
        XCTAssertEqual(ping.keys, ["version", "body", "ping", "sentAt"])
        assertNothingPrivate(in: ping.text, "Ping")

        let pong = try encodedJSON(PrismWireMessage(.pong(pingSentAt: 1, receivedAt: 2, repliedAt: 3)))
        XCTAssertEqual(pong.keys, ["version", "body", "pong", "pingSentAt", "receivedAt", "repliedAt"])
        assertNothingPrivate(in: pong.text, "Pong")
    }

    func testAMovieEncodesNoEpisodeKeys() throws {
        let activity = PrismActivity(title: PrismTitle(
            mediaType: .movie, tmdbId: "949", imdbId: "tt0113277", tvdbId: "1234",
            seasonNumber: 1, episodeNumber: 2, title: "Heat", seriesTitle: "Nope",
            year: 1995, durationSeconds: 10_200
        ))
        let (_, keys) = try encodedJSON(activity)
        XCTAssertEqual(
            keys,
            ["sessionID", "title", "mediaType", "tmdbId", "imdbId", "tvdbId", "year", "durationSeconds"]
        )
    }

    // MARK: Addresses without a scheme

    func testBareServerAddressesAreDroppedFromTitles() {
        let cases: [(String, String?)] = [
            ("Heat media.local:8096/library", "Heat"),
            ("Heat localhost:8096", "Heat"),
            ("Heat 192.168.1.5", "Heat"),
            ("Heat 10.0.0.2:32400/web", "Heat"),
            ("Heat media.example.net/items/42", "Heat"),
            ("192.168.1.5:8096", nil),
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(movie(title: raw).sanitised().title.isEmpty ? nil : movie(title: raw).sanitised().title,
                           expected, raw)
        }
        var shared = PrismTitle(mediaType: .episode, seasonNumber: 1, episodeNumber: 1, title: "Pilot",
                                seriesTitle: "Lost nas.local:5000/share")
        shared = shared.sanitised()
        XCTAssertEqual(shared.seriesTitle, "Lost")
    }

    func testOrdinaryTitlesWithSlashesColonsAndDotsAreKept() {
        for title in ["Face/Off", "Mr. Robot", "3:10 to Yuma", "2001: A Space Odyssey", "Ocean's 11",
                      "Mission: Impossible", "Dr. Strangelove", "M*A*S*H", "Star Wars: Episode IV"] {
            XCTAssertEqual(movie(title: title).sanitised().title, title, title)
        }
    }
}
