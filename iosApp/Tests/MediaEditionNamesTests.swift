import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Editions read from Emby and Jellyfin media sources, and the runtime a
/// detail page shows for the chosen cut.
final class MediaEditionNamesTests: XCTestCase {

    private func edition(_ name: String?, _ path: String?) -> MediaEditionNames.Edition? {
        MediaEditionNames.edition(sourceName: name, path: path)
    }

    func testReadsVersionSuffixTagAndWordsAfterTheYear() {
        XCTAssertEqual(edition("Extended", "/m/LOTR (2001)/The Fellowship of the Ring (2001) - Extended.mkv")?.key, "extended")
        XCTAssertEqual(edition(nil, "/m/The Fellowship of the Ring (2001) {edition-Extended}.mkv")?.key, "extended")
        XCTAssertEqual(edition(nil, "/m/Alien (1979) - Directors Cut [Remux-2160p].mkv")?.key, "directors_cut")
        XCTAssertEqual(edition(nil, "/m/13 Assassins (2010) Extended Cut [Remux-1080p].mkv")?.key, "extended")
        XCTAssertEqual(edition(nil, "/m/Blade Runner (1982) [The Final Cut].mkv")?.key, "final_cut")
        XCTAssertEqual(edition(nil, "/m/Movie (2001) - Theatrical 1080p.mkv")?.key, "theatrical")
        XCTAssertEqual(edition("Director's Cut", nil)?.key, "directors_cut")
    }

    func testKnownEditionsShowOneLabelAndOtherCutsKeepTheirName() {
        XCTAssertEqual(edition(nil, "/m/Wonderful Days (2003) {edition-Directors Cut}.mkv")?.label, "Director's Cut")
        let rogue = edition(nil, "/m/Days of Future Past (2014) - The Rogue Cut.mkv")
        XCTAssertEqual(rogue?.label, "The Rogue Cut")
        XCTAssertEqual(rogue?.key, "the_rogue_cut")
    }

    func testTitlesAndQualityNamesAreNotEditions() {
        XCTAssertNil(edition(nil, "/m/The Final Cut (2004).mkv"))
        XCTAssertNil(edition(nil, "/m/Extended Family (2015) [Bluray-1080p].mkv"))
        XCTAssertNil(edition(nil, "/m/Mission Impossible - Fallout (2018).mkv"))
        XCTAssertNil(edition("Mission Impossible - Fallout", nil))
        XCTAssertNil(edition(nil, "/m/Movie (2001) - 2160p.mkv"))
        XCTAssertNil(edition("2160p", nil))
        XCTAssertNil(edition("The Fellowship of the Ring (2001)", "/m/The Fellowship of the Ring (2001).mkv"))
    }

    func testEpisodeTitlesAreNotEditionsButTagsAre() {
        XCTAssertNil(edition(nil, "/tv/Show (2012) - S01E05 - The Final Cut.mkv"))
        XCTAssertEqual(edition(nil, "/tv/Show (2012) - S01E05 {edition-Extended}.mkv")?.key, "extended")
    }

    func testTagsKeepTheirOwnWordsUnlessExactlyKnown() {
        let compound = edition(nil, "/m/Movie (2001) {edition-Theatrical Remastered}.mkv")
        XCTAssertEqual(compound?.label, "Theatrical Remastered")
        XCTAssertNotEqual(compound?.key, edition(nil, "/m/Movie (2001) {edition-Theatrical}.mkv")?.key)
        XCTAssertEqual(edition(nil, "/m/Movie (2001) {edition-THEATRICAL CUT}.mkv")?.key, "theatrical")
    }

    func testACutsOwnYearDoesNotHideIt() {
        XCTAssertEqual(edition(nil, "/m/Blade Runner (1982) - Final Cut (2007).mkv")?.key, "final_cut")
        XCTAssertEqual(edition(nil, "/m/Alien (1979) - Director's Cut (2003) [Bluray-2160p].mkv")?.key, "directors_cut")
    }

    func testQualityWordsAndReleaseGroupsAreNotEditions() {
        XCTAssertNil(edition(nil, "/m/Movie (2020) - 4K Version.mkv"))
        XCTAssertNil(edition(nil, "/m/Movie (2020) - HD Version.mkv"))
        let tagged = "/m/Days of Future Past (2014) [imdbid-tt1877832] - The Rogue Cut [Bluray-2160p][HEVC]-FraMeSToR.mkv"
        XCTAssertEqual(edition(nil, tagged)?.key, "the_rogue_cut")
        XCTAssertEqual(edition(nil, "/m/Days of Future Past (2014) - The Rogue Cut 2160p.mkv")?.key, "the_rogue_cut")
        XCTAssertEqual(edition(nil, "/m/Days of Future Past (2014) - Rogue Cut-GROUP.mkv")?.key, "rogue_cut")
    }

    func testTagsInOtherScriptsKeepTheirOwnKeys() {
        let black = edition(nil, "/m/Movie (2001) {edition-白黒 Cut}.mkv")
        let colour = edition(nil, "/m/Movie (2001) {edition-カラー Cut}.mkv")
        XCTAssertEqual(black?.label, "白黒 Cut")
        XCTAssertNotNil(black?.key)
        XCTAssertNotEqual(black?.key, colour?.key)
    }

    func testANameIsReadOnlyWithoutAPathAndOnlyWhenItIsAnEdition() {
        XCTAssertEqual(edition("Extended", nil)?.key, "extended")
        XCTAssertNil(edition("The Final Cut", nil))
        XCTAssertNil(edition("The Long Cut", nil))
        XCTAssertNil(edition("Uncut Gems", nil))
        XCTAssertNil(edition("Uncut Gems", "/m/Uncut Gems (2019)/Uncut Gems (2019) [Remux-2160p].mkv"))
    }

    func testOtherEpisodeNamingIsNotAnEdition() {
        XCTAssertNil(edition(nil, "/tv/Show (2012) - S01E05E06 - The Final Cut.mkv"))
        XCTAssertNil(edition(nil, "/tv/Show (2012) - 1x05 - The Final Cut.mkv"))
        XCTAssertNil(edition(nil, "/tv/Show_S01E05_The_Final_Cut.mkv"))
        XCTAssertNil(edition(nil, "/tv/Show (2012)/Season 01/05 - The Final Cut.mkv"))
        XCTAssertNil(MediaEditionNames.edition(sourceName: nil, path: "/tv/Show/2024-03-15 - Special Edition.mkv", isEpisode: true))
        XCTAssertNil(MediaEditionNames.edition(sourceName: "Extended", path: nil, isEpisode: true))
        XCTAssertEqual(
            MediaEditionNames.edition(sourceName: nil, path: "/tv/Show - S01E05 {edition-Extended}.mkv", isEpisode: true)?.key,
            "extended"
        )
    }

    // MARK: - Runtime

    private func version(_ id: Int, seconds: Double, edition: String? = nil) -> FileVersion {
        FileVersion(
            fileId: id, fileName: nil, resolution: "2160p", codecVideo: nil, codecAudio: nil, hdr: nil,
            container: nil, fileSize: nil, duration: seconds, bitrate: nil, videoTracks: nil,
            audioTracks: nil, subtitleTracks: nil, chapters: nil, editionRaw: edition
        )
    }

    func testRuntimeFollowsTheChosenCut() {
        let theatrical = version(1, seconds: 10_680)
        let extended = version(2, seconds: 13_691, edition: "Extended")
        let versions = [theatrical, extended]
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: theatrical, versions: versions, fallback: 179), 178)
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: extended, versions: versions, fallback: 179), 228)
    }

    func testSameCutKeepsTheTitleRuntime() {
        let uhd = version(1, seconds: 7_190)
        let hd = version(2, seconds: 7_200)
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: uhd, versions: [uhd, hd], fallback: 121), 121)
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: nil, versions: [uhd, hd], fallback: 121), 121)
    }

    func testUnknownRuntimesFallBack() {
        let file = version(1, seconds: 7_200)
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: file, versions: [file], fallback: 0), 120)
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: file, versions: [file], fallback: nil), 120)
        let unknown = version(2, seconds: 0)
        XCTAssertNil(PlaybackEditions.runtimeMinutes(version: unknown, versions: [unknown], fallback: 0))
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: unknown, versions: [unknown, file], fallback: 118), 118)
        let corrupt = version(3, seconds: 1e22, edition: "Extended")
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: corrupt, versions: [corrupt], fallback: 179), 179)
    }

    /// Another copy with an impossible length doesn't make the shown file
    /// look like a different cut.
    func testAnotherFilesBadLengthKeepsTheTitleRuntime() {
        let file = version(1, seconds: 7_200)
        for seconds in [30, 1e22, .infinity, -5] {
            let versions = [file, version(2, seconds: seconds)]
            XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: file, versions: versions, fallback: 121), 121, "\(seconds)")
        }
    }

    func testNamedEditionShowsItsOwnRuntime() {
        let extended = version(1, seconds: 13_691, edition: "Extended")
        XCTAssertEqual(PlaybackEditions.runtimeMinutes(version: extended, versions: [extended], fallback: 179), 228)
    }
}
