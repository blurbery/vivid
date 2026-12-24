import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Which cut a title opens on, which files count inside it and which cut the
/// saved position belongs to.
final class EditionStateTests: XCTestCase {
    private typealias Place = EditionState.Place
    private typealias Remembered = EditionState.Remembered

    /// Extended comes first and has the best file; Theatrical has two.
    private let films = """
        [{"fileId":1,"resolution":"2160p","editionRaw":"Extended","editionKey":"extended"},
         {"fileId":2,"resolution":"1080p","editionRaw":"Theatrical","editionKey":"theatrical"},
         {"fileId":3,"resolution":"720p","editionRaw":"Theatrical","editionKey":"theatrical"}]
        """

    private func versions(_ json: String) throws -> [FileVersion] {
        try JSONDecoder().decode([FileVersion].self, from: Data(json.utf8))
    }

    private func progress(_ position: Double?, lastFile: Int? = nil, played: Bool = false) throws -> LeafItemUserData {
        var json: [String: Any] = ["durationSeconds": 7200]
        json["positionSeconds"] = position
        json["isInProgress"] = (position ?? 0) > 0
        json["lastFileId"] = lastFile
        json["played"] = played
        return try JSONDecoder().decode(LeafItemUserData.self, from: JSONSerialization.data(withJSONObject: json))
    }

    // MARK: One cut

    /// A title with one cut shows, for every pick, last file and quality,
    /// exactly the file it did, and its position counts for all of them.
    /// Whatever is remembered about it changes nothing.
    func testATitleWithOneCutIsUnchanged() throws {
        let titles = [
            #"[{"fileId":1,"resolution":"2160p"},{"fileId":2,"resolution":"1080p"},{"fileId":3}]"#,
            #"[{"fileId":1,"resolution":"2160p","editionKey":"extended"},{"fileId":2,"resolution":"720p","editionKey":"extended"}]"#,
            #"[{"fileId":1,"editionRaw":"Standard"},{"fileId":2,"resolution":"1080p"}]"#,
            "[]",
        ]
        let remembered = Remembered(chosen: "theatrical", playedWhenChosen: nil,
                                    place: Place(edition: "theatrical", position: 600))
        for title in titles {
            let files = try versions(title)
            for picked in [nil, 1, 2, 3, 9] {
                for last in [nil, 1, 2, 9] {
                    for quality in [nil, "original", "1080p", "720p"] {
                        for position in [nil, 0, 600, 7199] as [Double?] {
                            let userData = try progress(position, lastFile: last)
                            let state = EditionState(versions: files, userData: userData, remembered: remembered,
                                                     seriesChoice: "theatrical")
                            XCTAssertEqual(
                                state.version(picked: picked, preferredQualityId: quality)?.fileId,
                                DetailVersionSelection.displayVersion(
                                    versions: files, selectedFileId: picked, lastFileId: userData.resumeFileId,
                                    preferredQualityId: quality
                                )?.fileId
                            )
                            XCTAssertNil(state.opening)
                            XCTAssertEqual(state.files(in: state.opening), files)
                            XCTAssertTrue(files.allSatisfy { state.holdsPosition($0.fileId) })
                        }
                    }
                }
            }
        }
    }

    // MARK: The cut to open on

    /// Standard, then Theatrical, then the server's first, whatever has the
    /// best file.
    func testAnUnplayedTitleOpensOnTheDefaultCut() throws {
        func opening(_ json: String) throws -> String? {
            EditionState(versions: try versions(json), userData: nil).opening
        }
        XCTAssertEqual(try opening(films), "theatrical")
        XCTAssertEqual(try opening(#"[{"fileId":1,"editionKey":"extended"},{"fileId":2,"editionKey":"theatrical"},{"fileId":3}]"#), "standard")
        XCTAssertEqual(try opening(#"[{"fileId":1,"editionKey":"extended"},{"fileId":2}]"#), "standard",
                       "a mix of named and unnamed files")
        XCTAssertEqual(try opening(#"[{"fileId":1,"editionKey":"final_cut"},{"fileId":2,"editionKey":"extended"}]"#), "final_cut")
        XCTAssertEqual(try opening(#"[{"fileId":1,"editionKey":"x1","editionRaw":"IMAX"},{"fileId":2,"editionKey":"x2","editionRaw":"Theatrical Remastered"}]"#), "x2")
        XCTAssertEqual(try opening(#"[{"fileId":1,"editionKey":"theatrical"},{"fileId":2,"editionKey":"standard_uhd","editionRaw":"Standard Edition"}]"#), "standard_uhd")
    }

    /// Every server's details for a title with no place: no progress at all, a
    /// zero, or one too short to resume, with no file named. The best file is
    /// in another cut, and still doesn't choose it.
    func testATitleWithNoPlaceFollowsTheDefaultOrder() throws {
        for userData in [nil, try progress(nil), try progress(0), try progress(20)] {
            let state = EditionState(versions: try versions(films), userData: userData)
            XCTAssertEqual(state.opening, "theatrical")
            XCTAssertEqual(state.version(picked: nil, preferredQualityId: "original")?.fileId, 2)
            let mixed = EditionState(
                versions: try versions(#"[{"fileId":1,"resolution":"2160p","editionKey":"extended"},{"fileId":2,"resolution":"720p"}]"#),
                userData: userData
            )
            XCTAssertEqual(mixed.version(picked: nil, preferredQualityId: "original")?.fileId, 2)
        }
    }

    func testARememberedCutWinsOverTheOneInProgress() throws {
        let userData = try progress(600, lastFile: 2)
        let state = EditionState(versions: try versions(films), userData: userData,
                                 remembered: Remembered(chosen: "extended", playedWhenChosen: "theatrical"))
        XCTAssertEqual(state.opening, "extended")
        XCTAssertEqual(state.positionEdition, "theatrical")
        XCTAssertFalse(state.holdsPosition(1))
        XCTAssertTrue(state.holdsPosition(2))
        XCTAssertTrue(state.holdsPosition(3), "another file of the same cut keeps the position")
    }

    func testACutPlayedElsewhereSinceReplacesTheRememberedOne() throws {
        let chosen = Remembered(chosen: "extended", playedWhenChosen: "extended")
        let state = EditionState(versions: try versions(films), userData: try progress(600, lastFile: 3), remembered: chosen)
        XCTAssertEqual(state.opening, "theatrical")
        XCTAssertEqual(state.version(picked: nil, preferredQualityId: nil)?.fileId, 3)
    }

    func testTheCutInProgressWinsOverTheDefault() throws {
        let state = EditionState(versions: try versions(films), userData: try progress(600, lastFile: 1))
        XCTAssertEqual(state.opening, "extended")
        XCTAssertEqual(state.version(picked: nil, preferredQualityId: "720p")?.fileId, 1)
    }

    /// A series' cut applies to each episode that has it.
    func testASeriesChoiceAppliesOnlyWhereTheEpisodeHasThatCut() throws {
        let both = try versions(films)
        XCTAssertEqual(EditionState(versions: both, userData: nil, seriesChoice: "extended").opening, "extended")
        XCTAssertEqual(EditionState(versions: both, userData: nil, seriesChoice: "final_cut").opening, "theatrical")
    }

    // MARK: Versions inside a cut

    func testQualityPicksTheVersionInsideTheCut() throws {
        let state = EditionState(versions: try versions(films), userData: nil)
        XCTAssertEqual(state.version(picked: nil, preferredQualityId: "original")?.fileId, 2)
        XCTAssertEqual(state.version(picked: nil, preferredQualityId: "720p")?.fileId, 3)
        XCTAssertEqual(state.version(picked: 1, preferredQualityId: "720p")?.fileId, 1, "a pick is kept whatever its cut")
        XCTAssertEqual(state.version(picked: 99, preferredQualityId: "original")?.fileId, 2, "a pick that has gone is not")
        XCTAssertEqual(state.files(in: "theatrical").map(\.fileId), [2, 3])
        XCTAssertEqual(state.files(in: "gone").map(\.fileId), [1, 2, 3])
    }

    // MARK: The cut holding the position

    /// The place kept here speaks for the position it was made with, and
    /// says nothing once the title has moved on elsewhere.
    func testARememberedPlaceSpeaksOnlyForItsOwnPosition() throws {
        let files = try versions(films)
        let remembered = Remembered(place: Place(edition: "theatrical", position: 600))
        // The server's last file can be only the last one started, which
        // leaves the position exactly where it was.
        let same = EditionState(versions: files, userData: try progress(600, lastFile: 1), remembered: remembered)
        XCTAssertEqual(same.positionEdition, "theatrical")
        XCTAssertFalse(same.holdsPosition(1))

        let moved = EditionState(versions: files, userData: try progress(1200, lastFile: 1), remembered: remembered)
        XCTAssertEqual(moved.positionEdition, "extended")

        // Emby and Jellyfin name no file. The place still says where to open.
        let unknown = EditionState(versions: files, userData: try progress(1200), remembered: remembered)
        XCTAssertNil(unknown.positionEdition)
        XCTAssertEqual(unknown.opening, "theatrical")
        XCTAssertTrue(files.allSatisfy { unknown.holdsPosition($0.fileId) })
    }

    /// Emby and Jellyfin before anything is remembered: the file it always
    /// opened on, with Resume on every cut.
    func testAPartWatchedTitleWithAnUnknownCutKeepsWhatItDid() throws {
        let files = try versions(films)
        let state = EditionState(versions: files, userData: try progress(600))
        XCTAssertNil(state.opening)
        XCTAssertEqual(state.version(picked: nil, preferredQualityId: "original")?.fileId, 1)
        XCTAssertTrue(files.allSatisfy { state.holdsPosition($0.fileId) })
    }

    /// The file being watched was dropped, replaced or renamed into another
    /// cut: its place is still offered, on whatever is left.
    func testAPositionOutlivesTheFilesOfItsCut() throws {
        let remembered = Remembered(chosen: "extended", playedWhenChosen: "extended",
                                    place: Place(edition: "extended", position: 600))
        for left in [#"[{"fileId":7,"editionKey":"theatrical"}]"#,
                     #"[{"fileId":7,"editionKey":"theatrical"},{"fileId":8}]"#,
                     #"[{"fileId":7,"editionKey":"extended_cut"},{"fileId":8,"editionKey":"theatrical"}]"#] {
            let files = try versions(left)
            let state = EditionState(versions: files, userData: try progress(600, lastFile: 1), remembered: remembered)
            XCTAssertNil(state.positionEdition)
            XCTAssertNil(state.opening)
            XCTAssertTrue(files.allSatisfy { state.holdsPosition($0.fileId) })
        }
        // A new file of the same cut keeps both.
        let replaced = EditionState(
            versions: try versions(#"[{"fileId":8,"editionKey":"extended"},{"fileId":2,"editionKey":"theatrical"}]"#),
            userData: try progress(600, lastFile: 1), remembered: remembered
        )
        XCTAssertEqual(replaced.opening, "extended")
        XCTAssertTrue(replaced.holdsPosition(8))
        XCTAssertFalse(replaced.holdsPosition(2))
    }

    func testAPositionNotWorthResumingBelongsToNoCut() throws {
        for position in [nil, 0, 20, 7198] as [Double?] {
            let state = EditionState(versions: try versions(films), userData: try progress(position, lastFile: 2))
            XCTAssertNil(state.positionEdition)
            XCTAssertTrue(state.holdsPosition(1))
            XCTAssertEqual(state.opening, "theatrical")
        }
    }

    /// Silo names a file as soon as it starts, so one only looked at on
    /// another device doesn't choose the cut. One that was finished does.
    func testACutOnlyStartedElsewhereDoesNotChooseTheCut() throws {
        for position in [nil, 0, 20] as [Double?] {
            XCTAssertEqual(EditionState(versions: try versions(films), userData: try progress(position, lastFile: 1)).opening,
                           "theatrical")
        }
        XCTAssertEqual(
            EditionState(versions: try versions(films), userData: try progress(0, lastFile: 1, played: true)).opening, "extended")
    }
}
