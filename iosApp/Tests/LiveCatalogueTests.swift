import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The picker's lists and search, over a stand-in server.
@MainActor
final class LiveCatalogueTests: XCTestCase {
    /// What was asked for, from any thread.
    private final class Asked: Sendable {
        private let counts = Mutex(Counts())
        func withLock<Value: Sendable>(_ body: (inout Counts) -> Value) -> Value { counts.withLock { body(&$0) } }

        func answer(_ change: (inout Counts) -> Void) throws {
            let fails = withLock { counts in
                change(&counts)
                return counts.fails
            }
            if fails { throw URLError(.notConnectedToInternet) }
        }
    }

    private struct Counts {
        var series: [String] = []
        var people: [String] = []
        var notable = 0
        var picked: [String] = []
        var own = 0
        var rated = 0
        var watched: [LiveTitle] = []
        var watching: [LiveTitle] = []
        var known: [LiveTitle] = []
        var pageSize = 60
        var playlists = 0
        var looks = 0
        var studios = 0
        var fails = false
    }

    private let counts = Asked()
    /// Its own scope, as stacks and people are kept for every picker.
    private let scope = LiveScope(server: "catalogue-" + UUID().uuidString, profile: "one")

    private nonisolated static func collection(_ name: String, _ kind: LibraryCollectionKind = .regular) -> LiveCandidate {
        LiveCandidate(source: .collection(id: name, kind: kind, libraryID: 1), name: name, count: 9)
    }

    private func makeCatalogue() -> LiveCatalogue {
        let asked = counts
        let server = LiveServer(
            signIn: { nil }, listing: { _, _ in .init() }, episodes: { _, _, _ in .init(episodes: []) },
            title: { _, _ in throw CancellationError() }, season: { _, _ in nil },
            look: { source, _ in
                try asked.answer { $0.looks += 1 }
                let films = (0..<6).map { LiveTitle(id: "\(source.channelID)-\($0)", kind: .movie, title: "Film \($0)", seconds: 3600) }
                return .init(posters: (0..<3).map { .init(url: "\(source.channelID)-\($0)") },
                             contents: .init(films, count: nil, isWhole: false))
            },
            series: { query, offset, _, _ in
                try asked.answer { $0.series.append("\(query)@\(offset)") }
                let all = (0..<(query.isEmpty ? 150 : 2)).map { LiveCandidate(source: .series(id: "\(query)\($0)"), name: "\(query) Series \($0)") }
                let end = min(offset + asked.withLock { $0.pageSize }, all.count)
                return .init(candidates: Array(all[offset..<end]), nextOffset: end, hasMore: end < all.count)
            },
            people: { query, _ in
                try asked.answer { $0.people.append(query) }
                return [LiveCandidate(source: .person(id: 7, nativeID: nil), name: "\(query) Person")]
            },
            own: { _ in
                try asked.answer { $0.own += 1 }
                return asked.withLock { .init(watched: $0.watched) }
            },
            bestRated: { _ in
                try asked.answer { $0.rated += 1 }
                return []
            },
            leads: { picks, _, _ in
                try asked.answer {
                    $0.notable += 1
                    $0.picked = picks.map(\.title.id)
                }
                return [LiveCandidate(source: .person(id: 1, nativeID: nil), name: "Lead")]
            },
            playlists: { _ in
                try asked.answer { $0.playlists += 1 }
                return [Self.collection("Dark Playlist", .playlist)]
            }
        )
        let scope = scope
        return LiveCatalogue(server: server, shelf: .init(
            collections: { ([Self.collection("Zed Mine", .userCollections), Self.collection("The Dark"), Self.collection("Epics")], .ready) },
            studios: { ([LiveCandidate(source: .studio(brandID: "hbo"), name: "HBO")], .ready) },
            studio: { _ in
                asked.withLock { $0.studios += 1 }
                return .init([LiveTitle(id: "c", kind: .series, title: "Chernobyl")], count: 40, isWhole: false)
            },
            taste: { asked.withLock { ($0.watching, $0.known) } }, titles: { _ in [] }, casts: { _ in [:] },
            load: { _, _ in }, scope: { scope }
        ))
    }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    func testPlaylistsSitAmongTheCollections() async throws {
        let catalogue = makeCatalogue()
        catalogue.show(.collection)
        try await wait("playlists") { catalogue.candidates.count == 4 }
        XCTAssertEqual(catalogue.candidates.map(\.name), ["Zed Mine", "The Dark", "Dark Playlist", "Epics"])
        XCTAssertEqual(catalogue.status, .ready)
    }

    func testSeriesLoadAPageAtATime() async throws {
        let catalogue = makeCatalogue()
        catalogue.show(.series)
        try await wait("the first page") { catalogue.candidates.count == 60 }
        catalogue.reached(catalogue.candidates[3])
        catalogue.reached(catalogue.candidates[50])
        catalogue.reached(catalogue.candidates[51])
        try await wait("the second") { catalogue.candidates.count == 120 }
        catalogue.reached(catalogue.candidates[119])
        try await wait("the last") { catalogue.candidates.count == 150 }
        catalogue.reached(catalogue.candidates[149])
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(counts.withLock { $0.series }, ["@0", "@60", "@120"])
    }

    private static func series(_ id: String) -> LiveTitle { LiveTitle(id: id, kind: .series, title: "S\(id)", posterURL: "p\(id)") }

    /// The viewer's own, then well-known ones, then the rest, each once and
    /// still a page at a time.
    func testTheViewersSeriesComeFirst() async throws {
        counts.withLock {
            $0.watching = [Self.series("140")]
            $0.watched = [Self.series("7"), Self.series("140")]
            $0.known = [Self.series("7"), Self.series("99")]
        }
        let catalogue = makeCatalogue()
        catalogue.show(.series)
        try await wait("the opening") { catalogue.candidates.count == 62 }
        XCTAssertEqual(catalogue.candidates.prefix(5).map(\.source.channelID), ["140", "7", "99", "0", "1"].map { "series.\($0)" })
        XCTAssertEqual(catalogue.candidates[0].contents?.lead?.id, "140")
        // Something watched meanwhile doesn't move anything.
        counts.withLock { $0.watching = [Self.series("55")] }
        catalogue.show(.studio)
        catalogue.show(.series)
        try await wait("the same opening") { catalogue.candidates.count == 62 }
        XCTAssertEqual(catalogue.candidates[0].id, "series.140")
        for count in [121, 150] {
            catalogue.reached(try XCTUnwrap(catalogue.candidates.last))
            try await wait("\(count) series") { catalogue.candidates.count == count }
        }
        XCTAssertEqual(Set(catalogue.candidates.map(\.id)).count, 150)
        XCTAssertEqual(counts.withLock { [$0.own, $0.rated] }, [1, 0], "One look at the viewer's lists, and no last resort")
    }

    func testAPageOfRepeatsLeadsOnToTheNext() async throws {
        counts.withLock {
            $0.pageSize = 4
            $0.known = (0..<12).map { Self.series(String($0)) }
        }
        let catalogue = makeCatalogue()
        catalogue.show(.series)
        try await wait("the opening") { catalogue.candidates.count == 12 }
        catalogue.reached(try XCTUnwrap(catalogue.candidates.last))
        try await wait("something new") { catalogue.candidates.count == 16 }
    }

    func testPeopleComeFromTheViewersTitlesFirst() async throws {
        counts.withLock {
            $0.watching = [Self.series("w")]
            $0.known = [Self.series("k")]
        }
        let catalogue = makeCatalogue()
        catalogue.show(.person)
        try await wait("people") { catalogue.status == .ready }
        XCTAssertEqual(counts.withLock { $0.picked }, ["w", "k"])
        XCTAssertEqual(counts.withLock { $0.rated }, 0, "Best rated is only for when nothing is known to be popular")
    }

    /// One search for what was typed, and what's already up doesn't move.
    func testSearchCoversEveryKindOnce() async throws {
        let catalogue = makeCatalogue()
        catalogue.show(.series)
        for text in ["d", "da", "dark"] { catalogue.show(.series, query: text) }
        try await wait("its results") { catalogue.candidates.contains { $0.source.kind == .person } }
        XCTAssertEqual(catalogue.candidates.map(\.source.kind), [.collection, .collection, .series, .series, .person])
        XCTAssertEqual(counts.withLock { $0.people }, ["dark"])
        catalogue.show(.studio, query: "dark")
        XCTAssertEqual(counts.withLock { $0.people }, ["dark"], "A search is the same whichever kind is chosen")
        catalogue.show(.studio)
        try await wait("studios") { catalogue.candidates.map(\.name) == ["HBO"] }
    }

    func testPostersLoadOnceForEachStack() async throws {
        let first = makeCatalogue()
        first.show(.collection)
        try await wait("collections") { first.candidates.count == 4 }
        for candidate in first.candidates { await first.loadPosters(for: candidate) }
        try await wait("their posters") { first.candidates.allSatisfy { $0.posters.count == 3 } }
        let second = makeCatalogue()
        second.show(.collection)
        try await wait("collections again") { second.candidates.count == 4 }
        for candidate in second.candidates { await second.loadPosters(for: candidate) }
        try await wait("posters again") { second.candidates.allSatisfy { $0.posters.count == 3 } }
        XCTAssertEqual(counts.withLock { $0.looks }, 4)
    }

    // MARK: What's in it

    /// One read brings a collection's posters and what's in it, whichever
    /// picker asked and however often focus passes.
    func testWhatsInACollectionComesWithItsPosters() async throws {
        let catalogue = makeCatalogue()
        catalogue.show(.collection)
        try await wait("collections") { catalogue.candidates.count == 4 }
        let epics = try XCTUnwrap(catalogue.candidates.first { $0.name == "Epics" })
        XCTAssertNil(epics.contents)
        for _ in 0..<5 { await catalogue.loadContents(for: epics) }
        try await wait("what's in it") { catalogue.candidates.contains { $0.name == "Epics" && $0.contents != nil } }
        let known = try XCTUnwrap(catalogue.candidates.first { $0.name == "Epics" })
        XCTAssertEqual(known.contents?.lead?.id, "\(epics.id)-0")
        XCTAssertEqual(known.contents?.names.count, 6)
        XCTAssertEqual(known.contents?.count, 9, "The collection's own count stands in for a page without one")
        XCTAssertNil(known.contents?.seconds, "There's more than the page showed")
        XCTAssertEqual(known.posters.count, 3)
        await catalogue.loadContents(for: known)
        XCTAssertEqual(counts.withLock { $0.looks }, 1)
        XCTAssertEqual(catalogue.candidates.filter { $0.contents != nil }.count, 1, "Nobody else takes the answer")
    }

    /// Studios answer from the library on the device.
    func testAStudioIsLookedUpOnTheDevice() async throws {
        let catalogue = makeCatalogue()
        catalogue.show(.studio)
        try await wait("studios") { catalogue.candidates.count == 1 }
        let hbo = catalogue.candidates[0]
        await catalogue.loadPosters(for: hbo)
        XCTAssertEqual(counts.withLock { $0.studios }, 0, "The touch picker shows nothing of it, so it doesn't look")
        await catalogue.loadContents(for: hbo)
        try await wait("what's in it") { catalogue.candidates[0].contents != nil }
        XCTAssertEqual(catalogue.candidates[0].contents?.names, ["Chernobyl"])
        XCTAssertEqual(catalogue.candidates[0].contents?.count, 40)
        XCTAssertEqual(counts.withLock { [$0.looks, $0.studios] }, [0, 1])
    }

    func testATileThatHasGoneAsksForNothing() async throws {
        let catalogue = makeCatalogue()
        catalogue.show(.collection)
        try await wait("collections") { catalogue.candidates.count == 4 }
        counts.withLock { $0.fails = true }
        await catalogue.loadContents(for: catalogue.candidates[1])
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(catalogue.candidates.allSatisfy { $0.contents == nil }, "A failure leaves the tile as it was")
        counts.withLock { $0.fails = false }
        await catalogue.loadContents(for: catalogue.candidates[1])
        try await wait("it to work next time") { catalogue.candidates[1].contents != nil }
    }

    func testRunningTimeIsOnlySaidWhenItsKnown() {
        func film(_ id: String, _ seconds: Double?) -> LiveTitle { LiveTitle(id: id, kind: .movie, title: id, seconds: seconds) }
        let series = LiveTitle(id: "s", kind: .series, title: "s")
        XCTAssertEqual(LiveCandidate.Contents([film("a", 3600), film("b", 1800)], count: nil, isWhole: true).seconds, 5400)
        XCTAssertNil(LiveCandidate.Contents([film("a", 3600), film("b", nil)], count: nil, isWhole: true).seconds)
        XCTAssertNil(LiveCandidate.Contents([film("a", 3600)], count: 9, isWhole: false).seconds)
        XCTAssertNil(LiveCandidate.Contents([film("a", 3600), series], count: nil, isWhole: true).seconds)
        XCTAssertNil(LiveCandidate.Contents([], count: nil, isWhole: true).seconds)
        XCTAssertEqual(LiveCandidate.Contents([film("a", 3600)], count: 9, isWhole: true).count, 1)
    }

    func testAFailureCanBeTriedAgain() async throws {
        let catalogue = makeCatalogue()
        counts.withLock { $0.fails = true }
        catalogue.show(.person)
        try await wait("failing") { catalogue.status == .failed }
        counts.withLock { $0.fails = false }
        catalogue.retry()
        try await wait("people") { catalogue.candidates.map(\.name) == ["Lead"] && catalogue.status == .ready }
        let other = makeCatalogue()
        other.show(.person)
        try await wait("people again") { other.status == .ready }
        XCTAssertEqual(counts.withLock { $0.notable }, 2, "The day's people are kept")
    }
}
