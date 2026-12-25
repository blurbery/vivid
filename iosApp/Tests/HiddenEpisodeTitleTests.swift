import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Hide Episode Titles Too: an episode the viewer hasn't reached loses its
/// title on the episode lists and in Calendar, and Reveal brings one back.
final class HiddenEpisodeTitleTests: XCTestCase {
    private func episode(_ number: Int, season: Int = 1, played: Bool = false) throws -> EpisodeListItem {
        let json = """
        {"contentId":"s\(season)e\(number)","seasonNumber":\(season),"episodeNumber":\(number),
         "title":"Secret \(number)","overview":"Something happens.","userData":{"played":\(played)}}
        """
        return try JSONDecoder().decode(EpisodeListItem.self, from: Data(json.utf8))
    }

    private func page() throws -> [EpisodeListItem] {
        [try episode(1, played: true), try episode(2), try episode(3), try episode(4)]
    }

    private var position: EpisodeSpoilerPolicy.Position { .init(season: 1, episode: 2) }

    private func spoken(_ episode: EpisodeListItem) -> String {
        episodeRailAccessibilityLabel(
            seasonNumber: episode.seasonNumber, episodeNumber: episode.episodeNumber, title: episode.title,
            metadata: nil, isCurrent: false, isPlayed: false
        )
    }

    func testOnlyEpisodesAheadOfTheViewerLoseTheirTitles() throws {
        let page = try page()
        let hidden = EpisodeSpoilerPolicy.cover(page, after: position, hidingTitles: true)
        XCTAssertEqual(hidden.map(\.title), ["Secret 1", "Secret 2", nil, nil])
        XCTAssertEqual(hidden.map(\.hidesTitle), [false, false, true, true])
        XCTAssertEqual(hidden.map(\.contentId), page.map(\.contentId))
        XCTAssertFalse(spoken(hidden[2]).contains("Secret"), "VoiceOver reads the hidden title")
        XCTAssertTrue(spoken(hidden[2]).contains("3"))
        // With the switch off, the titles stay as they always have.
        let covered = EpisodeSpoilerPolicy.cover(page, after: position)
        XCTAssertEqual(covered.map(\.title), page.map(\.title))
        XCTAssertEqual(covered.map(\.hidesTitle), [false, false, false, false])
        XCTAssertEqual(covered.map(\.hidesSpoilers), [false, false, true, true])
    }

    func testRevealShowsOneEpisodeAsItIs() async throws {
        let page = try page()
        let revealed = await MainActor.run {
            let reveals = EpisodeReveals()
            reveals.reveal(page[2])
            return reveals.episodeIds
        }
        let shown = EpisodeSpoilerPolicy.cover([1: page], after: position, hidingTitles: true, revealed: revealed)[1]
        XCTAssertEqual(shown?[2], page[2])
        XCTAssertEqual(shown?.map(\.title), ["Secret 1", "Secret 2", "Secret 3", nil])
    }

    func testTheMarkForAHiddenTitleIsNeverSaved() throws {
        let hidden = try episode(3).coveringSpoilers(hidingTitle: true)
        let decoded = try JSONDecoder().decode(EpisodeListItem.self, from: JSONEncoder().encode(hidden))
        XCTAssertFalse(decoded.hidesTitle)
    }

    func testCalendarKeepsTheNumberAndDropsTheName() {
        func line(season: Int?, number: Int?, name: String? = "Secret", hidingName: Bool) -> String {
            UpcomingEpisode(
                seriesContentId: "show", seriesTitle: "Show", posterUrl: nil, posterThumbhash: nil,
                season: season, number: number, name: name, day: Date(timeIntervalSince1970: 0), airsAt: nil,
                source: .watchlist
            ).episodeLine(hidingName: hidingName)
        }
        XCTAssertEqual(line(season: 1, number: 5, hidingName: false), "S1 · E5 · Secret")
        XCTAssertEqual(line(season: 1, number: 5, hidingName: true), "S1 · E5")
        XCTAssertEqual(line(season: nil, number: nil, hidingName: true), "")
    }

    /// The switch counts only while Hide Episode Spoilers is on, and keeps
    /// its own value while it's off.
    func testTheSwitchDependsOnHideEpisodeSpoilers() throws {
        let name = "HiddenEpisodeTitleTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        func saved() -> Bool {
            PlayerSettings.savedHidesEpisodeTitles(scopeID: PlayerSettings.currentScopeIdentifier, defaults: defaults)
        }
        let settings = PlayerSettings(defaults: defaults)
        XCTAssertFalse(settings.hideFutureEpisodeTitles)
        settings.hideFutureEpisodeTitles = true
        XCTAssertFalse(settings.hidesEpisodeTitles)
        XCTAssertFalse(saved())
        settings.hideFutureEpisodeSpoilers = true
        XCTAssertTrue(settings.hidesEpisodeTitles)
        XCTAssertTrue(saved())
        settings.hideFutureEpisodeSpoilers = false
        XCTAssertFalse(settings.hidesEpisodeTitles)
        XCTAssertFalse(saved())
        XCTAssertTrue(PlayerSettings(defaults: defaults).hideFutureEpisodeTitles)
        XCTAssertFalse(PlayerSettings.savedHidesEpisodeTitles(scopeID: "another-profile", defaults: defaults))
    }

    /// An untitled episode's card never had the number's own line, so it
    /// keeps no space for one, and can still be revealed.
    func testAnUntitledEpisodeHasNoTitleToMakeRoomFor() throws {
        let hidden = try episode(3).coveringSpoilers(hidingTitle: true)
        XCTAssertTrue(hidden.hidesTitle && hidden.hidesOwnTitle)
        for title in ["null", "\"  \""] {
            let json = #"{"contentId":"e","seasonNumber":1,"episodeNumber":3,"title":\#(title)}"#
            let untitled = try JSONDecoder().decode(EpisodeListItem.self, from: Data(json.utf8)).coveringSpoilers(hidingTitle: true)
            XCTAssertTrue(untitled.hidesTitle)
            XCTAssertFalse(untitled.hidesOwnTitle)
        }
    }

    /// Play and More on a season the viewer hasn't reached name its first
    /// episode to the queue as the episode's card does.
    @MainActor
    func testPlayAndMoreQueueAnEpisodeAsItsCardShowsIt() throws {
        func season(_ number: Int) throws -> Season {
            let userData = #"{"played":false,"watchedCount":0,"unplayedCount":1}"#
            let json = #"{"contentId":"season-\#(number)","seasonNumber":\#(number),"episodeCount":1,"userData":\#(userData)}"#
            return try JSONDecoder().decode(Season.self, from: Data(json.utf8))
        }
        let model = ItemDetailViewModel()
        model.seasons = [try season(1), try season(2)]
        model.selectedSeason = model.seasons[1]
        let ahead = try episode(1, season: 2)
        model.episodes = [ahead]
        model.episodesBySeason = [2: [ahead]]
        let hidden = model.titleHiddenIfNeeded(ahead, reveals: nil, hidesTitles: true)
        XCTAssertTrue(hidden.hidesTitle)
        XCTAssertNil(hidden.title)
        XCTAssertEqual(model.titleHiddenIfNeeded(ahead, reveals: nil, hidesTitles: false), ahead)
        let reveals = EpisodeReveals()
        reveals.reveal(ahead)
        XCTAssertEqual(model.titleHiddenIfNeeded(ahead, reveals: reveals, hidesTitles: true), ahead)
        // The season the viewer is up to.
        let current = try episode(1)
        model.episodesBySeason[1] = [current]
        XCTAssertEqual(model.titleHiddenIfNeeded(current, reveals: nil, hidesTitles: true), current)

        #if os(iOS)
        let json = #"{"contentId":"season-2","type":"season","title":"Season 2"}"#
        let detail = try JSONDecoder().decode(ItemDetail.self, from: Data(json.utf8))
        let action = MobileDetailSession(model: model).queueAction(for: ahead, in: detail, covered: {
            model.titleHiddenIfNeeded($0, reveals: nil, hidesTitles: true)
        })
        let entry = try XCTUnwrap(action)()
        XCTAssertTrue(entry.hidesTitle)
        XCTAssertFalse(entry.displayTitle.contains("Secret"))
        #endif
    }

    /// The number is already in the row, so it isn't said twice.
    func testTheQueueDoesNotRepeatAHiddenTitlesNumber() {
        var entry = PlaybackQueueEntry(contentId: "e", title: "Episode 5", seriesTitle: "Show", seasonNumber: 1, episodeNumber: 5)
        XCTAssertEqual(entry.displayTitle, "Show · S1:E5 · Episode 5")
        entry.hidesTitle = true
        XCTAssertEqual(entry.displayTitle, "Show · S1:E5")
    }
}
