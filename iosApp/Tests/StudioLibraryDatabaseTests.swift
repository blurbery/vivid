import SQLite3
import Synchronization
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

    /// Pages of `count` movies each, with IDs that carry on from `first`.
    private func page(_ count: Int, from first: Int) throws -> [StudioLibraryDatabase.Entry] {
        try (first..<first + count).map { entry(try item("m\($0)", "Film \($0)", year: 2000)) }
    }

    func testABatchIsCommittedOnceItHasGrownEnough() throws {
        let url = folder.appendingPathComponent("i.sqlite")
        let library = try StudioLibraryDatabase(url: url, writable: true, commitInterval: 0, commitGrowth: 0.5,
                                                maxBatchAge: 3_600)
        let reader = try StudioLibraryDatabase(url: url, writable: false)
        try library.add(try page(8, from: 0), media: .movie, progress: .init(offset: 8, isDone: false))
        XCTAssertEqual(reader.titleCount, 8, "An empty file takes the first batch straight away")

        try library.add(try page(2, from: 8), media: .movie, progress: .init(offset: 10, isDone: false))
        XCTAssertEqual(reader.titleCount, 8, "2 more titles on 8 isn't half as many again")
        // Titles already added don't count: this page offers 3 and adds 1.
        try library.add(try page(3, from: 8), media: .movie, progress: .init(offset: 11, isDone: false))
        XCTAssertEqual(reader.titleCount, 8, "3 more titles on 8 still isn't")
        XCTAssertEqual(library.titleCount, 11)
        try library.add(try page(1, from: 11), media: .movie, progress: .init(offset: 12, isDone: false))
        XCTAssertEqual(reader.titleCount, 12, "4 more titles on 8 is, so the batch is committed")
        XCTAssertEqual(reader.progress(.movie), .init(offset: 12, isDone: false))

        // The batch count starts again, against the 12 now committed.
        try library.add(try page(5, from: 12), media: .movie, progress: .init(offset: 17, isDone: false))
        XCTAssertEqual(reader.titleCount, 12)
        try library.add(try page(1, from: 17), media: .movie, progress: .init(offset: 18, isDone: true))
        XCTAssertEqual(reader.titleCount, 18)
    }

    private final class BatchClock: Sendable {
        let time = Mutex(Date(timeIntervalSince1970: 0))
    }

    func testAnOldBatchIsCommittedHoweverLittleItAdds() throws {
        let url = folder.appendingPathComponent("j.sqlite")
        let clock = BatchClock()
        let library = try StudioLibraryDatabase(url: url, writable: true, commitInterval: 0, commitGrowth: 0.5,
                                                maxBatchAge: 60, now: { clock.time.withLock { $0 } })
        let reader = try StudioLibraryDatabase(url: url, writable: false)
        try library.add(try page(100, from: 0), media: .movie, progress: .init(offset: 100, isDone: false))
        XCTAssertEqual(reader.titleCount, 100)

        try library.add(try page(1, from: 100), media: .movie, progress: .init(offset: 101, isDone: false))
        XCTAssertEqual(reader.titleCount, 100, "A young batch that adds little waits")
        clock.time.withLock { $0.addTimeInterval(61) }
        try library.add(try page(1, from: 101), media: .movie, progress: .init(offset: 102, isDone: false))
        XCTAssertEqual(reader.titleCount, 102, "Past its greatest age, the batch is committed with the next page")
    }

    func testAResumedReadCountsTheTitlesAlreadySaved() throws {
        let url = folder.appendingPathComponent("k.sqlite")
        do {
            let library = try StudioLibraryDatabase(url: url, writable: true)
            try library.add(try page(8, from: 0), media: .movie, progress: .init(offset: 8, isDone: false))
        }
        let resumed = try StudioLibraryDatabase(url: url, writable: true, commitInterval: 0, commitGrowth: 0.5,
                                                maxBatchAge: 3_600)
        let reader = try StudioLibraryDatabase(url: url, writable: false)
        XCTAssertEqual(reader.titleCount, 8)
        try resumed.add(try page(3, from: 8), media: .movie, progress: .init(offset: 11, isDone: false))
        XCTAssertEqual(reader.titleCount, 8, "3 more titles on the 8 saved before isn't half as many again")
        try resumed.add(try page(1, from: 11), media: .movie, progress: .init(offset: 12, isDone: false))
        XCTAssertEqual(reader.titleCount, 12)
    }

    func testAnUndonePageDoesNotCountTowardsTheNextCommit() throws {
        let url = folder.appendingPathComponent("l.sqlite")
        let library = try StudioLibraryDatabase(url: url, writable: true, commitInterval: 0, commitGrowth: 0.5,
                                                maxBatchAge: 3_600)
        let reader = try StudioLibraryDatabase(url: url, writable: false)
        try library.add(try page(8, from: 0), media: .movie, progress: .init(offset: 8, isDone: false))
        XCTAssertEqual(reader.titleCount, 8)
        // A stray details row where the thirteenth title's will go makes its
        // page fail after adding two titles.
        var raw: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &raw), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(raw, "INSERT INTO blobs (id, item) VALUES (13, x'00')", nil, nil, nil), SQLITE_OK)
        sqlite3_close(raw)

        try library.add(try page(2, from: 8), media: .movie, progress: .init(offset: 10, isDone: false))
        XCTAssertThrowsError(try library.add(try page(4, from: 100), media: .movie, progress: .init(offset: 14, isDone: false)))
        XCTAssertEqual(library.titleCount, 10, "The failed page is undone")
        try library.add(try page(1, from: 10), media: .movie, progress: .init(offset: 11, isDone: false))
        XCTAssertEqual(reader.titleCount, 8, "The batch has saved 3 titles, and the 2 undone don't make it 5")
        try library.add(try page(1, from: 11), media: .movie, progress: .init(offset: 12, isDone: false))
        XCTAssertEqual(reader.titleCount, 12, "The fourth saved title brings the batch to half as many again")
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
