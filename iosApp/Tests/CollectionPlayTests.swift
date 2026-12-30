import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Play on a collection or playlist: where it starts and what it queues.
@MainActor
final class CollectionPlayTests: XCTestCase {
    private func item(_ id: String, type: String = "movie", played: Bool? = false) throws -> BrowseItem {
        var row: [String: Any] = ["contentId": id, "type": type, "title": "Title \(id)"]
        if let played { row["userState"] = ["played": played, "isFavorite": false, "inWatchlist": false] }
        return try JSONDecoder().decode(BrowseItem.self, from: JSONSerialization.data(withJSONObject: row))
    }

    func testItStartsAtTheFirstTitleNotWatched() async throws {
        func plan(_ titles: [BrowseItem]) async throws -> [String] {
            let titles = CollectionPlay.supported(titles)
            let first = try await CollectionPlay.first(in: titles) { .init(contentId: $0.contentId, title: $0.title) }
            guard let first else { return [] }
            return [first.title.contentId] + CollectionPlay.following(in: titles, after: first.index).map(\.contentId)
        }
        let titles = try [item("1", played: true), item("2", played: true), item("3"), item("4", played: true), item("5")]
        let fromThree = try await plan(titles)
        XCTAssertEqual(fromThree, ["3", "4", "5"])
        let watched = try await plan([item("1", played: true), item("2", played: true)])
        XCTAssertEqual(watched, ["1", "2"])
        let mixed = try await plan([item("season", type: "season"), item("1", played: nil), item("show", type: "series")])
        XCTAssertEqual(mixed, ["1", "show"])
        let empty = try await plan([])
        XCTAssertEqual(empty, [])
    }

    func testASeriesWithNothingToPlayIsPassedOverButAFailureIsNot() async throws {
        let titles = try [item("empty", type: "series"), item("2")]
        let first = try await CollectionPlay.first(in: titles) { item in
            item.contentId == "empty" ? nil : .init(contentId: item.contentId, title: item.title)
        }
        XCTAssertEqual(first?.title.contentId, "2")
        XCTAssertEqual(first?.index, 1)
        do {
            _ = try await CollectionPlay.first(in: titles) { _ in throw URLError(.timedOut) }
            XCTFail("a failed read must not start a later title")
        } catch {
            XCTAssertEqual(CollectionPlay.failure(for: error), .unreachable)
        }
    }

    func testAWatchedTitleStartsOnlyWhenNothingElseCan() async throws {
        let titles = try [item("2", played: true), item("empty", type: "series"), item("3")]
        for (unplayable, expected) in [(["empty"], "3"), (["empty", "3"], "2")] {
            let first = try await CollectionPlay.first(in: titles) { item in
                unplayable.contains(item.contentId) ? nil : .init(contentId: item.contentId, title: item.title)
            }
            XCTAssertEqual(first?.title.contentId, expected)
        }
    }

    func testTheRestKeepsItsOrderHoweverItsReadsFinish() async throws {
        let titles = try (0..<30).map { try item(String($0)) }
        let rest = await CollectionPlay.resolved(CollectionPlay.following(in: titles, after: 4)) { item in
            try await Task.sleep(for: .milliseconds(Int(item.contentId)! % 7))
            if item.contentId == "9" { throw URLError(.timedOut) }
            return .init(contentId: item.contentId, title: item.title)
        }
        XCTAssertEqual(rest.map(\.contentId), (5..<30).filter { $0 != 9 }.map(String.init))
    }

    func testAHugeCollectionQueuesALimitedRunWithoutSkipping() throws {
        let films = try (0..<400).map { try item(String($0)) }
        let queued = CollectionPlay.following(in: films, after: 0)
        XCTAssertEqual(queued.map(\.contentId), (1...CollectionPlay.queueLimit).map(String.init))
        let shows = try (0..<60).map { try item(String($0), type: $0 % 2 == 0 ? "series" : "movie") }
        let mixed = CollectionPlay.following(in: shows, after: 0)
        XCTAssertEqual(mixed.map(\.contentId), (1...(CollectionPlay.seriesLimit * 2 + 1)).map(String.init))
    }

    func testTheQueueKeepsWhatTheViewerAddedAndDropsTheLastCollection() {
        let queue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
        queue.add(.init(contentId: "mine", title: "Mine"), next: false)
        CollectionPlay.enqueue(["1", "2", "3"].map { .init(contentId: $0, title: $0) }, in: queue)
        XCTAssertEqual(queue.entries.map(\.contentId), ["1", "2", "3", "mine"])
        // The titles that needed a request join after the ones that didn't.
        CollectionPlay.extend(["later", "last"].map { .init(contentId: $0, title: $0) }, in: queue)
        XCTAssertEqual(queue.entries.map(\.contentId), ["1", "2", "3", "later", "last", "mine"])
        for id in ["1", "2", "3", "later", "last"] { queue.remove(queue.entries.first { $0.contentId == id }!.id) }
        CollectionPlay.extend([.init(contentId: "slow", title: "slow")], in: queue)
        XCTAssertEqual(queue.entries.map(\.contentId), ["slow", "mine"], "even once the others have played")
        CollectionPlay.enqueue(["4", "5"].map { .init(contentId: $0, title: $0) }, in: queue)
        XCTAssertEqual(queue.entries.map(\.contentId), ["4", "5", "mine"])
        // As the next collection starts, before its own titles are read.
        CollectionPlay.removeLeftovers(from: queue)
        XCTAssertEqual(queue.entries.map(\.contentId), ["mine"])
    }

    /// Or an unrelated episode played later is followed by the collection.
    func testATitleTheViewerStartsOnItsOwnEndsTheCollection() {
        let stamp = VividPlaybackHold.shared.viewerStamp()
        let starts: [(name: String, ends: Bool, start: (AppRouter) -> Void)] = [
            ("Play elsewhere", true, { $0.presentPlayer(contentId: "episode", viewerStart: stamp) }),
            ("a download", true, { $0.presentOfflinePlayer(downloadId: "d", contentId: "episode", viewerStart: stamp) }),
            ("the collection's own Play", false, { $0.presentPlayer(contentId: "0", viewerStart: stamp, keepsCollectionQueue: true) }),
            ("a pick from the queue", false, { $0.presentPlayer(contentId: "1", queueEntryID: UUID(), viewerStart: stamp) }),
            ("a title nobody here started", false, { $0.presentPlayer(contentId: "group") }),
        ]
        for (name, ends, start) in starts {
            let queue = PlaybackQueue { .init(server: "s", profile: "p", account: "a") }
            queue.add(.init(contentId: "mine", title: "Mine"), next: false)
            CollectionPlay.enqueue(["1", "2"].map { .init(contentId: $0, title: $0) }, in: queue)
            start(AppRouter())
            XCTAssertEqual(queue.entries.map(\.contentId), ends ? ["mine"] : ["1", "2", "mine"], name)
        }
    }

    /// Play starts an episode whose file came early; the queue waits for it.
    func testTheQueueLeavesOutAnEpisodeThatHasNotAired() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for (date, queues) in [("2020-01-01", true), ("2040-01-01", false), (nil, true)] as [(String?, Bool)] {
            XCTAssertEqual(CollectionPlay.mayPlay(airDate: date, forQueue: true, now: now), queues, date ?? "no date")
            XCTAssertTrue(CollectionPlay.mayPlay(airDate: date, forQueue: false, now: now))
        }
    }

    func testReadingTheRestStopsWithItsPlayer() async throws {
        for replaced in [true, false] {
            let router = AppRouter()
            router.presentPlayer(contentId: "1")
            let player = try XCTUnwrap(router.presentedPlayer?.id)
            var stops = 0
            Task {
                await CollectionPlay.closed(player, in: router)
                stops += 1
            }
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(stops, 0)
            if replaced { router.presentPlayer(contentId: "2") } else { router.presentedPlayer = nil }
            try await Task.sleep(for: .milliseconds(50))
            router.presentPlayer(contentId: "3")
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(stops, 1)
        }
    }

    /// A title put in a playlist twice plays twice; a collection's own pages
    /// can repeat one by accident, which doesn't.
    func testOnlyAPlaylistKeepsItsRepeats() async throws {
        let titles = try ["a", "b", "a", "c"].map { try item($0) }
        for (kind, expected) in [(LibraryCollectionKind.playlist, ["a", "b", "a", "c"]), (.regular, ["a", "b", "c"])] {
            let body = try JSONEncoder().encode(titles)
            let model = LibraryCollectionDetailView.Model(account: { nil }, cachedPage: { _ in nil }) { _, _, _, _ in
                try JSONDecoder().decode(CatalogResponse.self, from: Data(#"{"items":"#.utf8) + body + Data(#","hasMore":false}"#.utf8))
            }
            await model.refresh(.init(libraryId: 0, collectionId: "test-repeats", kind: kind))
            XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"], "the grid shows each once")
            let played = try await model.everyTitle(limit: 10).map(\.contentId)
            XCTAssertEqual(played, expected)
        }
        ResponseCache.shared.remove(CacheKey.collectionItems("test-repeats"))
    }
}
