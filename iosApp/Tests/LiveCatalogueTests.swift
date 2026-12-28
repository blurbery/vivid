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
        var playlists = 0
        var posters = 0
        var fails = false
    }

    private let counts = Asked()
    /// Its own scope, as stacks and people are kept for every picker.
    private let scope = LiveScope(server: "catalogue-" + UUID().uuidString, profile: "one")

    private nonisolated static func collection(_ name: String, _ kind: LibraryCollectionKind = .regular) -> LiveCandidate {
        LiveCandidate(source: .collection(id: name, kind: kind, libraryID: 1), name: name)
    }

    private func makeCatalogue() -> LiveCatalogue {
        let asked = counts
        let server = LiveServer(
            signIn: { nil }, listing: { _, _ in .init() }, episodes: { _, _, _ in .init(episodes: []) },
            title: { _, _ in throw CancellationError() }, season: { _, _ in nil },
            posters: { source, _ in
                try asked.answer { $0.posters += 1 }
                return (0..<3).map { .init(url: "\(source.channelID)-\($0)") }
            },
            series: { query, offset, _, _ in
                try asked.answer { $0.series.append("\(query)@\(offset)") }
                let all = (0..<(query.isEmpty ? 150 : 2)).map { LiveCandidate(source: .series(id: "\(query)\($0)"), name: "\(query) Series \($0)") }
                let end = min(offset + 60, all.count)
                return .init(candidates: Array(all[offset..<end]), nextOffset: end, hasMore: end < all.count)
            },
            people: { query, _ in
                try asked.answer { $0.people.append(query) }
                return [LiveCandidate(source: .person(id: 7, nativeID: nil), name: "\(query) Person")]
            },
            notablePeople: { _ in
                try asked.answer { $0.notable += 1 }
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
        XCTAssertEqual(counts.withLock { $0.posters }, 4)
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
