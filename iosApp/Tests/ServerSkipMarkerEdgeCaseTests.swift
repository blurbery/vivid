import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Edge cases of the skip markers Vivid takes from the server itself: Emby's
/// chapter markers and Jellyfin's media segments. The usual cases are in
/// `EmbyAdapterTests` and `JellyfinAdapterTests`. Whether a live server sends
/// these shapes is still unchecked; these pin what Vivid makes of them.
final class ServerSkipMarkerEdgeCaseTests: XCTestCase {
    // MARK: - Emby chapter markers

    func testEmbyMarkerTypesAreReadWhateverTheirCaseAndInAnyOrder() {
        let markers = EmbyAdapter.markers(chapters: [
            chapter(2_400, "creditsstart"),
            chapter(120, "INTROEND"),
            chapter(30, "introStart"),
            chapter(0, "Chapter"),
        ], duration: 2_500)
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 30, end: 120))
        XCTAssertEqual(range(markers["credits"]), TimeRange(start: 2_400, end: 2_500))
        XCTAssertNil(markers["recap"], "Emby has no recap marker")
        XCTAssertEqual(Set(markers.keys), ["intro", "credits"])
        XCTAssertTrue(EmbyAdapter.markers(chapters: [], duration: 2_500).isEmpty)
        XCTAssertTrue(EmbyAdapter.markers(chapters: [chapter(0, "Chapter"), chapter(600, nil)], duration: 2_500).isEmpty)
    }

    func testTheEarliestIntroStartAndTheFirstIntroEndAfterItMakeTheIntro() {
        let markers = EmbyAdapter.markers(chapters: [
            chapter(10, "IntroEnd"),
            chapter(300, "IntroStart"),
            chapter(30, "IntroStart"),
            chapter(400, "IntroEnd"),
            chapter(120, "IntroEnd"),
        ], duration: 2_500)
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 30, end: 120),
                       "An IntroEnd before the intro starts isn't its end")
    }

    /// The three-minute limit is only for an intro with no `IntroEnd`.
    func testAnIntroEndOfItsOwnIsUsedHoweverLongTheIntro() {
        let markers = EmbyAdapter.markers(chapters: [chapter(30, "IntroStart"), chapter(600, "IntroEnd")], duration: 2_500)
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 30, end: 600))
    }

    func testAnIntroEndAtTheIntroStartIsNoEnd() {
        let same = EmbyAdapter.markers(chapters: [chapter(30, "IntroStart"), chapter(30, "IntroEnd")], duration: 2_500)
        XCTAssertNil(same["intro"], "An intro of no length, with no chapter after it")
        let next = EmbyAdapter.markers(chapters: [
            chapter(30, "IntroStart"), chapter(30, "IntroEnd"), chapter(95, "Chapter"),
        ], duration: 2_500)
        XCTAssertEqual(range(next["intro"]), TimeRange(start: 30, end: 95), "The next chapter ends it instead")
    }

    func testAnUnendedIntroRunsToTheNextChapterOnlyWithinThreeMinutes() {
        XCTAssertEqual(EmbyAdapter.maximumUnendedIntroSeconds, 180)
        func intro(nextChapterAt seconds: Double) -> TimeRange? {
            range(EmbyAdapter.markers(chapters: [
                chapter(0, "Chapter"), chapter(30, "IntroStart"), chapter(seconds, "Chapter"),
            ], duration: 2_500)["intro"])
        }
        XCTAssertEqual(intro(nextChapterAt: 31), TimeRange(start: 30, end: 31))
        XCTAssertEqual(intro(nextChapterAt: 210), TimeRange(start: 30, end: 210), "Exactly three minutes still counts")
        XCTAssertNil(intro(nextChapterAt: 210.5), "Past three minutes the skip could jump over the episode")
        XCTAssertNil(intro(nextChapterAt: 1_200))
        // The chapter before the intro, or at its start, is never its end.
        XCTAssertNil(intro(nextChapterAt: 30))
        XCTAssertNil(intro(nextChapterAt: 12))
    }

    /// "The next chapter" is the next chapter entry of any type, so a
    /// credits marker close behind an unended intro ends it.
    func testTheNextChapterMayBeAMarkerOfAnotherKind() {
        let markers = EmbyAdapter.markers(chapters: [chapter(30, "IntroStart"), chapter(150, "CreditsStart")], duration: 200)
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 30, end: 150))
        XCTAssertEqual(range(markers["credits"]), TimeRange(start: 150, end: 200))
    }

    func testCreditsNeedAStartInsideAKnownRuntime() {
        func credits(at seconds: Double, duration: Double) -> TimeRange? {
            range(EmbyAdapter.markers(chapters: [chapter(seconds, "CreditsStart")], duration: duration)["credits"])
        }
        XCTAssertEqual(credits(at: 2_400, duration: 2_500), TimeRange(start: 2_400, end: 2_500))
        XCTAssertEqual(credits(at: 0, duration: 2_500), TimeRange(start: 0, end: 2_500))
        XCTAssertNil(credits(at: 2_400, duration: 0), "Without a runtime there's no end to give the credits")
        XCTAssertNil(credits(at: 2_500, duration: 2_500), "Credits starting at the very end have no length")
        XCTAssertNil(credits(at: 2_600, duration: 2_500), "A marker past the end belongs to another cut")

        let two = EmbyAdapter.markers(chapters: [chapter(2_450, "CreditsStart"), chapter(2_300, "CreditsStart")], duration: 2_500)
        XCTAssertEqual(range(two["credits"]), TimeRange(start: 2_300, end: 2_500), "The earliest credits marker wins")
    }

    /// A chapter whose position isn't a number is left out altogether: it is
    /// neither a marker at zero nor the "next chapter" that ends an intro.
    func testAChapterWithoutANumericPositionIsIgnored() {
        let text: [String: Any] = ["StartPositionTicks": "300000000", "MarkerType": "IntroStart"]
        let missing: [String: Any] = ["MarkerType": "IntroStart"]
        let null: [String: Any] = ["StartPositionTicks": NSNull(), "MarkerType": "CreditsStart"]
        let markers = EmbyAdapter.markers(chapters: [text, missing, null, chapter(120, "IntroEnd")], duration: 2_500)
        XCTAssertTrue(markers.isEmpty)

        let unplaced: [String: Any] = ["Name": "Chapter 2", "MarkerType": "Chapter"]
        let unended = EmbyAdapter.markers(chapters: [chapter(30, "IntroStart"), unplaced], duration: 2_500)
        XCTAssertNil(unended["intro"])
    }

    func testANegativePositionCountsAsTheStart() {
        let negative: [String: Any] = ["StartPositionTicks": -50_000_000, "MarkerType": "IntroStart"]
        let markers = EmbyAdapter.markers(chapters: [negative, chapter(90, "IntroEnd")], duration: 2_500)
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 0, end: 90))
    }

    /// Emby's item reply as it arrives, decoded from JSON, through the
    /// version builder to the model the player reads.
    func testAnEmbyChapterListFromJSONReachesTheFileVersion() throws {
        let json = #"""
        [
          {"StartPositionTicks":0,"Name":"Chapter 1","MarkerType":"Chapter","ChapterIndex":0},
          {"StartPositionTicks":600100000,"Name":"Intro","MarkerType":"IntroStart","ChapterIndex":1},
          {"StartPositionTicks":1501250000,"Name":"Intro End","MarkerType":"IntroEnd","ChapterIndex":2},
          {"StartPositionTicks":24005000000,"Name":"Credits","MarkerType":"CreditsStart","ChapterIndex":3}
        ]
        """#
        let chapters = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil))
        let source: [String: Any] = ["Id": "mediasource_1", "RunTimeTicks": 25_000_000_000]
        let version: FileVersion = try EmbyAdapter.decode(adapter.version(source, chapters: chapters))
        XCTAssertEqual(try XCTUnwrap(version.intro).start, 60.01, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(version.intro).end, 150.125, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(version.credits).start, 2_400.5, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(version.credits).end, 2_500, accuracy: 0.000_001)
        XCTAssertNil(version.recap)
    }

    // MARK: - Emby versions of one item

    func testAVersionIsTheSameCutWithinTwoSecondsEitherWay() {
        XCTAssertEqual(EmbyAdapter.sameCutToleranceSeconds, 2)
        let item: [String: Any] = ["MediaSources": [
            ["Id": "main", "RunTimeTicks": 60_000_000_000],
            ["Id": "two-longer", "RunTimeTicks": 60_020_000_000],
            ["Id": "two-shorter", "RunTimeTicks": 59_980_000_000],
            ["Id": "longer", "RunTimeTicks": 60_025_000_000],
            ["Id": "shorter", "RunTimeTicks": 59_975_000_000],
            ["Id": "no-runtime", "RunTimeTicks": 0],
            ["Id": "text-runtime", "RunTimeTicks": "60000000000"],
        ]]
        let sources = EmbyAdapter.versionSources(item, duration: 6_000)
        XCTAssertEqual(sources.map { $0.source["Id"] as? String },
                       ["main", "two-longer", "two-shorter", "longer", "shorter", "no-runtime", "text-runtime"])
        XCTAssertEqual(sources.map(\.usesItemChapters), [true, true, true, false, false, false, false])
    }

    /// With several versions and no runtime on the item, nothing says which
    /// one the chapters came from, so none gets them.
    func testSeveralVersionsOfAnItemWithoutARuntimeGetNoMarkers() {
        let item: [String: Any] = ["MediaSources": [
            ["Id": "a", "RunTimeTicks": 60_000_000_000], ["Id": "b", "RunTimeTicks": 60_000_000_000],
        ]]
        XCTAssertEqual(EmbyAdapter.versionSources(item, duration: 0).map(\.usesItemChapters), [false, false])
        XCTAssertTrue(EmbyAdapter.versionSources([:], duration: 6_000).isEmpty)
        XCTAssertTrue(EmbyAdapter.versionSources(["MediaSources": [[String: Any]]()], duration: 6_000).isEmpty)
    }

    // MARK: - Jellyfin media segments

    func testJellyfinSegmentTypesAreReadWhateverTheirCase() {
        let markers = JellyfinAdapter.markers(segments: ["Items": [
            segment("INTRO", 10, 60), segment("outro", 2_500, 2_600), segment("Recap", 0, 8),
            segment("Preview", 2_600, 2_630), segment("Commercial", 700, 760), segment("Unknown", 1, 2),
        ]])
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 10, end: 60))
        XCTAssertEqual(range(markers["credits"]), TimeRange(start: 2_500, end: 2_600), "Jellyfin calls the credits Outro")
        XCTAssertEqual(range(markers["recap"]), TimeRange(start: 0, end: 8))
        XCTAssertEqual(Set(markers.keys), ["intro", "credits", "recap"], "Previews and commercials aren't skip markers")
    }

    func testTheEarliestValidSegmentOfEachKindWins() {
        let markers = JellyfinAdapter.markers(segments: ["Items": [
            segment("Intro", 900, 990),
            segment("Intro", 5, 5),
            segment("Intro", 8, 3),
            segment("Intro", 100, 160),
            segment("Outro", 2_500, 2_600),
            segment("Outro", 2_400, 2_400),
        ]])
        XCTAssertEqual(range(markers["intro"]), TimeRange(start: 100, end: 160),
                       "An empty or backwards segment doesn't win for starting earlier")
        XCTAssertEqual(range(markers["credits"]), TimeRange(start: 2_500, end: 2_600))
        XCTAssertNil(markers["recap"])
    }

    func testASegmentWithoutBothNumericTicksIsIgnored() {
        let markers = JellyfinAdapter.markers(segments: ["Items": [
            ["Type": "Intro", "StartTicks": "100000000", "EndTicks": 600_000_000],
            ["Type": "Intro", "StartTicks": 100_000_000],
            ["Type": "Outro", "EndTicks": 26_000_000_000],
            ["Type": "Recap", "StartTicks": NSNull(), "EndTicks": 50_000_000],
            ["StartTicks": 0, "EndTicks": 50_000_000],
            ["Type": 1, "StartTicks": 0, "EndTicks": 50_000_000],
        ] as [[String: Any]]])
        XCTAssertTrue(markers.isEmpty)
    }

    func testANegativeSegmentStartCountsAsTheStartOfTheFile() {
        let markers = JellyfinAdapter.markers(segments: ["Items": [
            ["Type": "Recap", "StartTicks": -30_000_000, "EndTicks": 80_000_000] as [String: Any],
        ]])
        XCTAssertEqual(range(markers["recap"]), TimeRange(start: 0, end: 8))
    }

    func testAReplyThatIsNotASegmentListGivesNoMarkers() {
        XCTAssertTrue(JellyfinAdapter.markers(segments: nil).isEmpty)
        XCTAssertTrue(JellyfinAdapter.markers(segments: [segment("Intro", 10, 60)]).isEmpty, "A bare list, not Jellyfin's reply")
        XCTAssertTrue(JellyfinAdapter.markers(segments: "Items").isEmpty)
        XCTAssertTrue(JellyfinAdapter.markers(segments: [:] as [String: Any]).isEmpty)
        XCTAssertTrue(JellyfinAdapter.markers(segments: ["Items": "none"]).isEmpty)
        XCTAssertTrue(JellyfinAdapter.markers(
            segments: ["Items": [[String: Any]](), "TotalRecordCount": 0] as [String: Any]).isEmpty)
        XCTAssertTrue(JellyfinAdapter.markers(segments: ["items": [segment("Intro", 10, 60)]]).isEmpty,
                      "Jellyfin writes Items with a capital")
    }

    /// Jellyfin's `GET /MediaSegments/{id}` reply as it arrives, decoded from
    /// JSON, kept on the media source and read by the version builder.
    func testAJellyfinSegmentReplyFromJSONReachesTheFileVersion() throws {
        let source = "33333333333333333333333333333333"
        let json = #"""
        {"Items":[
          {"Id":"a1b2c3d4e5f60718293a4b5c6d7e8f90","ItemId":"33333333333333333333333333333333","Type":"Recap","StartTicks":0,"EndTicks":450050000},
          {"Id":"b1b2c3d4e5f60718293a4b5c6d7e8f90","ItemId":"33333333333333333333333333333333","Type":"Intro","StartTicks":600100000,"EndTicks":1501250000},
          {"Id":"c1b2c3d4e5f60718293a4b5c6d7e8f90","ItemId":"33333333333333333333333333333333","Type":"Outro","StartTicks":24005000000,"EndTicks":25000000000}
        ],"TotalRecordCount":3,"StartIndex":0}
        """#
        let reply = try JSONSerialization.jsonObject(with: Data(json.utf8))
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test", token: nil, userID: nil, identity: nil))

        let with: FileVersion = try JellyfinAdapter.decode(
            adapter.version(["Id": source, "RunTimeTicks": 25_000_000_000, JellyfinAdapter.mediaSegmentsKey: reply]))
        XCTAssertEqual(try XCTUnwrap(with.recap).start, 0, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(with.recap).end, 45.005, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(with.intro).start, 60.01, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(with.intro).end, 150.125, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(with.credits).start, 2_400.5, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(with.credits).end, 2_500, accuracy: 0.000_001)

        // A source that never got segments (an older server, a failed or
        // slow request) simply has no server markers.
        let without: FileVersion = try JellyfinAdapter.decode(adapter.version(["Id": source, "RunTimeTicks": 25_000_000_000]))
        XCTAssertNil(without.intro)
        XCTAssertNil(without.credits)
        XCTAssertNil(without.recap)
    }

    // MARK: - Helpers

    private func chapter(_ seconds: Double, _ type: String?) -> [String: Any] {
        var value: [String: Any] = ["StartPositionTicks": Int64((seconds * 10_000_000).rounded()), "Name": "Chapter"]
        value["MarkerType"] = type
        return value
    }

    private func segment(_ type: String, _ start: Double, _ end: Double) -> [String: Any] {
        ["Type": type, "StartTicks": Int64((start * 10_000_000).rounded()), "EndTicks": Int64((end * 10_000_000).rounded())]
    }

    private func range(_ value: Any?) -> TimeRange? {
        guard let value = value as? [String: Double], let start = value["start"], let end = value["end"] else { return nil }
        return TimeRange(start: start, end: end)
    }
}
