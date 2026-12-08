import SQLite3
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class StudioLibraryDatabaseTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func item(_ id: String, _ title: String, year: Int?, type: String = "movie",
                      networks: [String]? = nil, poster: String? = nil) throws -> BrowseItem {
        var fields: [String: Any] = ["contentId": id, "type": type, "title": title]
        fields["year"] = year
        fields["networks"] = networks
        fields["posterUrl"] = poster
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func entry(_ item: BrowseItem, tmdb: String? = nil) -> StudioLibraryDatabase.Entry {
        StudioLibraryDatabase.Entry(item: item, tmdbId: tmdb)
    }

    func testKeysGoToTheFirstTitleAndRepeatsAreSkipped() throws {
        let library = try StudioLibraryDatabase(url: folder.appendingPathComponent("a.sqlite"), writable: true)
        try library.add([
            entry(try item("1", "Dune", year: 2021), tmdb: "438631"),
            entry(try item("2", "Dune", year: 2021)),
            entry(try item("3", "Arrival", year: nil)),
        ], media: .movie, progress: .init(offset: 3, isDone: false))
        // A title added on the server shifts the next page, so one comes twice.
        try library.add([entry(try item("3", "Arrival", year: nil))], media: .movie, progress: .init(offset: 4, isDone: true))

        XCTAssertEqual(library.item(media: .movie, key: "438631")?.contentId, "1")
        let byTitle = try XCTUnwrap(library.lookup(media: .movie, key: StudiosNetworksStore.titleKey("Dune", year: 2021)))
        XCTAssertEqual(byTitle.item.contentId, "1", "The first title keeps its title and year key")
        XCTAssertEqual(byTitle.tmdbId, "438631")
        XCTAssertNil(library.item(media: .series, key: "438631"), "Movies and series keep separate keys")
        XCTAssertEqual(library.titleCount, 3)
        XCTAssertEqual(Set(library.searchTitles().map(\.contentId)), ["1", "2", "3"], "Search reads every title")
        XCTAssertEqual(library.progress(.movie), .init(offset: 4, isDone: true))
        XCTAssertNil(library.progress(.series))
    }

    func testItemsKeepTheOrderAskedForAndSkipMissingOnes() throws {
        let library = try StudioLibraryDatabase(url: folder.appendingPathComponent("b.sqlite"), writable: true)
        let titles = try (0..<1_200).map { try item("m\($0)", "Film \($0)", year: 2000) }
        try library.add(titles.map { entry($0) }, media: .movie, progress: .init(offset: 1_200, isDone: true))
        let wanted = ["m1199", "gone", "m0", "m600"]
        XCTAssertEqual(library.items(contentIds: wanted).map(\.contentId), ["m1199", "m0", "m600"])
        let backwards = Array(titles.map(\.contentId).reversed())
        XCTAssertEqual(library.items(contentIds: backwards).map(\.contentId), backwards,
                       "Order holds across the 500-title chunks")
        let stop = StudioLibraryDatabase.StopFlag()
        stop.set()
        XCTAssertEqual(library.items(contentIds: backwards, stop: stop), [], "A stopped read returns nothing")
    }

    func testTagsListMoviesThenSeriesInReadOrder() throws {
        let library = try StudioLibraryDatabase(url: folder.appendingPathComponent("c.sqlite"), writable: true)
        try library.add([entry(try item("s1", "B Show", year: 2020, type: "series", networks: ["Netflix"]))],
                        media: .series, progress: .init(offset: 1, isDone: true))
        try library.add([
            entry(try item("f1", "A Film", year: 2020, networks: ["Netflix"])),
            entry(try item("f2", "C Film", year: 2021)),
        ], media: .movie, progress: .init(offset: 2, isDone: true))
        XCTAssertEqual(library.taggedIDs(brand: "netflix"), ["f1", "s1"])
        XCTAssertEqual(library.taggedIDs(brand: "hbo"), [])
    }

    func testProgressAndTitlesSurviveReopeningAndReadOnlyOpens() throws {
        let url = folder.appendingPathComponent("d.sqlite")
        do {
            let library = try StudioLibraryDatabase(url: url, writable: true)
            try library.add([entry(try item("1", "Dune", year: 2021))], media: .movie, progress: .init(offset: 200, isDone: false))
            try library.setMeta("revision", value: "5")
        }
        let reopened = try StudioLibraryDatabase(url: url, writable: false)
        XCTAssertEqual(reopened.progress(.movie), .init(offset: 200, isDone: false))
        XCTAssertEqual(reopened.meta("revision"), "5")
        XCTAssertEqual(reopened.titleCount, 1)
    }

    func testPagesAreCommittedTogether() throws {
        let url = folder.appendingPathComponent("f.sqlite")
        let library = try StudioLibraryDatabase(url: url, writable: true, commitInterval: 3_600)
        try library.add([entry(try item("1", "Dune", year: 2021))], media: .movie, progress: .init(offset: 1, isDone: false))
        try library.add([entry(try item("2", "Arrival", year: 2016))], media: .movie, progress: .init(offset: 2, isDone: false))
        let reader = try StudioLibraryDatabase(url: url, writable: false)
        XCTAssertEqual(reader.titleCount, 0, "Pages wait for the batch to be committed")
        XCTAssertEqual(library.titleCount, 2, "The read sees its own pages straight away")
        try library.commit()
        XCTAssertEqual(reader.titleCount, 2)
        XCTAssertEqual(reader.progress(.movie), .init(offset: 2, isDone: false))

        let eager = try StudioLibraryDatabase(url: folder.appendingPathComponent("g.sqlite"), writable: true, commitInterval: 0)
        try eager.add([entry(try item("1", "Dune", year: 2021))], media: .movie, progress: .init(offset: 1, isDone: true))
        let eagerReader = try StudioLibraryDatabase(url: eager.url, writable: false)
        XCTAssertEqual(eagerReader.titleCount, 1, "A batch past its interval is committed with the page that ends it")
    }

    func testAFailedPageLeavesTheRestOfItsBatch() throws {
        let url = folder.appendingPathComponent("h.sqlite")
        let library = try StudioLibraryDatabase(url: url, writable: true, commitInterval: 3_600)
        // A stray details row where the second title's will go makes that page fail.
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "INSERT INTO blobs (id, item) VALUES (2, x'00')", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        try library.add([entry(try item("1", "Dune", year: 2021))], media: .movie, progress: .init(offset: 1, isDone: false))
        XCTAssertThrowsError(try library.add([entry(try item("2", "Arrival", year: 2016))], media: .movie,
                                             progress: .init(offset: 2, isDone: false)))
        try library.add([], media: .series, progress: .init(offset: 0, isDone: true))
        library.close()

        let reopened = try StudioLibraryDatabase(url: url, writable: false)
        XCTAssertEqual(reopened.titleCount, 1, "Only the failed page is undone")
        XCTAssertEqual(reopened.progress(.movie), .init(offset: 1, isDone: false), "Progress stays with the last saved page")
        XCTAssertEqual(reopened.progress(.series), .init(offset: 0, isDone: true))
    }

    func testEarliestPosterExpiryIgnoresUnsignedLinks() throws {
        let library = try StudioLibraryDatabase(url: folder.appendingPathComponent("e.sqlite"), writable: true)
        XCTAssertNil(library.earliestPosterExpiry())
        try library.add([
            entry(try item("1", "A", year: 2020, poster: "https://silo.example.com/api/v2/artwork/a.webp?exp=1791100000&sig=1")),
            entry(try item("2", "B", year: 2020, poster: "https://silo.example.com/api/v2/artwork/b.webp?exp=1791000000&sig=2")),
            entry(try item("3", "C", year: 2020, poster: "https://emby.example.com/Items/3/Images/Primary?tag=x")),
        ], media: .movie, progress: .init(offset: 3, isDone: true))
        XCTAssertEqual(library.earliestPosterExpiry(), Date(timeIntervalSince1970: 1_791_000_000))
    }
}
