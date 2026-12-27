import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// All Unwatched, What to Hide and Hide on Home Too. `EpisodeSpoilerPolicyTests`
/// holds Later Episodes to what the switch has always done.
@MainActor
final class EpisodeSpoilerOptionsTests: XCTestCase {
    private func episode(_ season: Int, _ number: Int, played: Bool = false, inProgress: Bool = false) throws -> EpisodeListItem {
        let json = """
        {"contentId":"s\(season)e\(number)","seasonNumber":\(season),"episodeNumber":\(number),"title":"Secret \(number)",
         "overview":"Something happens.","userData":{"played":\(played),"isInProgress":\(inProgress)}}
        """
        return try JSONDecoder().decode(EpisodeListItem.self, from: Data(json.utf8))
    }

    private func card(_ fields: String, type: String = "episode") throws -> SectionItem {
        let json = #"{"contentId":"ep1","type":"\#(type)","title":"Secret","seriesTitle":"Show","seasonNumber":1,"episodeNumber":2,\#(fields)}"#
        return try JSONDecoder().decode(SectionItem.self, from: Data(json.utf8))
    }

    private func settings() throws -> (PlayerSettings, UserDefaults) {
        let name = "EpisodeSpoilerOptionsTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return (PlayerSettings(defaults: defaults), defaults)
    }

    func testAllUnwatchedCoversEverythingNotWatched() throws {
        let pages = [0: [try episode(0, 1)],
                     1: [try episode(1, 1, played: true), try episode(1, 2, inProgress: true), try episode(1, 3)]]
        func covered(_ scope: EpisodeSpoilerScope) -> [Int: [Bool]] {
            let position = EpisodeSpoilerPolicy.position(for: scope, seasons: [], pages: pages)
            return EpisodeSpoilerPolicy.cover(pages, after: position).mapValues { $0.map(\.hidesSpoilers) }
        }
        XCTAssertEqual(covered(.off), [0: [false], 1: [false, false, false]])
        XCTAssertEqual(covered(.later), [0: [false], 1: [false, false, true]])
        XCTAssertEqual(covered(.allUnwatched), [0: [true], 1: [false, true, true]])
    }

    func testWhatToHideLeavesTheOtherPartAlone() throws {
        let original = try episode(1, 1)
        let images = original.coveringSpoilers(.images)
        XCTAssertTrue(images.blursStill)
        XCTAssertEqual(images.overview, original.overview)
        let descriptions = original.coveringSpoilers(.descriptions)
        XCTAssertFalse(descriptions.blursStill)
        XCTAssertNotEqual(descriptions.overview, original.overview)
        XCTAssertEqual(descriptions.title, original.title)
    }

    /// The switch earlier versions saved is Later Episodes, and Off keeps
    /// the other choices for next time.
    func testTheMenuKeepsTheOldSwitchsMeaning() async throws {
        let (settings, defaults) = try settings()
        XCTAssertEqual(settings.episodeSpoilerScope, .off)
        settings.hideFutureEpisodeSpoilers = true
        XCTAssertEqual(settings.episodeSpoilerScope, .later)
        XCTAssertEqual(settings.episodeSpoilerContent, .imagesAndDescriptions)

        settings.hideEpisodeSpoilersOnHome = true
        XCTAssertFalse(settings.hidesSpoilersOnHome, "Home can't tell which episodes are later ones")
        settings.episodeSpoilerScope = .allUnwatched
        settings.episodeSpoilerContent = .images
        XCTAssertTrue(settings.hidesSpoilersOnHome)
        let restored = PlayerSettings(defaults: defaults)
        XCTAssertEqual(restored.episodeSpoilerScope, .allUnwatched)
        XCTAssertEqual(restored.episodeSpoilerContent, .images)
        XCTAssertTrue(restored.hidesSpoilersOnHome)

        settings.episodeSpoilerScope = .off
        XCTAssertFalse(settings.hidesSpoilersOnHome)
        XCTAssertTrue(settings.hideEpisodeSpoilersOnHome)
        // Reset also puts Direct Connections back on, for the whole device.
        let live = SiloDirectFeature.defaults
        SiloDirectFeature.defaults = defaults
        defer { SiloDirectFeature.defaults = live }
        await settings.resetAllDeviceSettings()
        XCTAssertFalse(settings.hideEpisodeSpoilersOnHome)
        XCTAssertEqual(settings.episodeSpoilerContent, .imagesAndDescriptions)
    }

    func testHomeCoversOnlyUnwatchedEpisodesOnceAsked() throws {
        let (settings, _) = try settings()
        let unwatched = try card(#""overview":"Something happens.""#)
        let watched = try card(#""userState":{"played":true,"isFavorite":false,"inWatchlist":false}"#)
        settings.hideFutureEpisodeTitles = true
        settings.episodeSpoilerScope = .allUnwatched
        XCTAssertFalse(HomeEpisodeSpoilers.covers(unwatched, settings: settings))
        XCTAssertEqual(HomeEpisodeSpoilers.captioned(unwatched, settings: settings), unwatched)

        settings.hideEpisodeSpoilersOnHome = true
        XCTAssertTrue(HomeEpisodeSpoilers.covers(unwatched, settings: settings))
        XCTAssertFalse(HomeEpisodeSpoilers.covers(watched, settings: settings))
        XCTAssertFalse(HomeEpisodeSpoilers.covers(try card(#""year":2020"#, type: "movie"), settings: settings))
        // A card's own mark counts before the server's catches up.
        XCTAssertFalse(HomeEpisodeSpoilers.covers(unwatched, played: true, settings: settings))
        XCTAssertTrue(HomeEpisodeSpoilers.covers(watched, played: false, settings: settings))
        let shown = HomeEpisodeSpoilers.captioned(unwatched, settings: settings)
        XCTAssertEqual(EpisodeCardCaption.statusCardLine(for: shown), "S1 E2")
        XCTAssertFalse(try XCTUnwrap(EpisodeCardCaption.accessibilityLabel(for: shown)).contains("Secret"))
        settings.hideFutureEpisodeTitles = false
        XCTAssertEqual(HomeEpisodeSpoilers.captioned(unwatched, settings: settings), unwatched)
    }

    /// Series and season artwork is never blurred.
    func testOnlyTheEpisodesOwnStillCountsAsOne() throws {
        let silo = try card(#""posterUrl":"p","backdropUrl":"b","seriesBackdropUrl":"s""#)
        func isStill(_ url: String, _ item: SectionItem, _ provider: MediaServerProvider) -> Bool {
            HomeEpisodeSpoilers.isEpisodeStill(url, of: item, provider: provider)
        }
        XCTAssertTrue(isStill("b", silo, .silo))
        XCTAssertFalse(isStill("p", silo, .silo))
        XCTAssertFalse(isStill("s", silo, .silo))
        XCTAssertFalse(isStill("looked-up-series-background", silo, .silo))
        XCTAssertFalse(isStill("", silo, .silo))
        let told = try card(#""posterUrl":"p","backdropUrl":"b","posterIsEpisodeStill":true,"backdropIsEpisodeStill":false"#)
        XCTAssertTrue(isStill("p", told, .silo))
        XCTAssertFalse(isStill("b", told, .silo))
        for provider in [MediaServerProvider.emby, .jellyfin] {
            XCTAssertTrue(isStill("https://tv.invalid/emby/Items/ep1/Images/Primary?tag=a", silo, provider))
            XCTAssertFalse(isStill("https://tv.invalid/emby/Items/ep12/Images/Primary?tag=a", silo, provider))
            // Jellyfin can put an episode's own backdrop where the series' goes.
            let own = "https://tv.invalid/Items/ep1/Images/Backdrop?tag=a"
            XCTAssertTrue(isStill(own, try card(#""seriesBackdropUrl":"\#(own)""#), provider))
            XCTAssertFalse(isStill("https://tv.invalid/emby/Items/show/Images/Backdrop?tag=a", silo, provider))
        }
    }
}
