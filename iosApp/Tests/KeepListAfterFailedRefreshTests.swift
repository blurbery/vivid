import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Refreshing a collection, a playlist or a filtered Watchlist or Favourites
/// swaps in what the server sends. A failed refresh keeps the titles on
/// screen and their paging, unless the server refused the list or they belong
/// to another account.
@MainActor
final class KeepListAfterFailedRefreshTests: XCTestCase {
    private typealias Model = LibraryCollectionDetailView.Model
    private typealias Source = LibraryCollectionDetailView.Source

    private struct Request: Equatable {
        let offset: Int
        let snapshot: String?
    }

    /// Answers requests one at a time, when the test says so.
    @MainActor
    private final class Server {
        private(set) var requests: [Request] = []
        private var waiting: [CheckedContinuation<CatalogResponse, Error>] = []

        func answer(offset: Int, snapshot: String?) async throws -> CatalogResponse {
            requests.append(Request(offset: offset, snapshot: snapshot))
            return try await withCheckedThrowingContinuation { waiting.append($0) }
        }

        /// Waits until `count` requests have been made in all.
        func waitForRequests(_ count: Int) async {
            for _ in 0..<10_000 where requests.count < count { await Task.yield() }
            XCTAssertEqual(requests.count, count)
        }

        /// Answers the oldest request still waiting, or the newest.
        func reply(_ result: Result<CatalogResponse, Error>, toNewest: Bool = false) {
            guard !waiting.isEmpty else { return XCTFail("Nothing is waiting for an answer") }
            (toNewest ? waiting.removeLast() : waiting.removeFirst()).resume(with: result)
        }
    }

    private let server = Server()
    // Set by the tests and cleared in tearDown, all on the main thread;
    // tearDown overrides a nonisolated method.
    nonisolated(unsafe) private var cacheKeys: [String] = []

    override func tearDown() {
        let keys = cacheKeys
        MainActor.assumeIsolated { keys.forEach(ResponseCache.shared.remove) }
        cacheKeys = []
        super.tearDown()
    }

    private func source(_ kind: LibraryCollectionKind = .regular) -> Source {
        let id = "keep-list-\(UUID().uuidString)"
        cacheKeys.append(CacheKey.collectionItems(id))
        return Source(libraryId: 1, collectionId: id, kind: kind)
    }

    private func page(_ ids: [String], hasMore: Bool = false, snapshot: String? = nil) throws -> CatalogResponse {
        let items = ids.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)"}"# }
        let pinned = snapshot.map { #","snapshot":"\#($0)""# } ?? ""
        let json = #"{"items":[\#(items.joined(separator: ","))],"has_more":\#(hasMore)\#(pinned)}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CatalogResponse.self, from: Data(json.utf8))
    }

    private static func authority(_ profile: String) -> MainTabLibraryAuthority? {
        MainTabLibraryAuthority(serverId: "server", profileId: profile)
    }

    private func model(
        account: @escaping @MainActor () -> MainTabLibraryAuthority? = { authority("one") },
        cached: CatalogResponse? = nil
    ) -> Model {
        let server = server
        return Model(account: account, cachedPage: { _ in cached }) { _, offset, _, snapshot in
            try await server.answer(offset: offset, snapshot: snapshot)
        }
    }

    private func ids(_ model: Model) -> [String] { model.items.map(\.contentId) }

    /// Runs `work`, answering its one request with `result`.
    private func answering(
        _ result: Result<CatalogResponse, Error>, _ work: @escaping @MainActor () async -> Void
    ) async {
        let expected = server.requests.count + 1
        let task = Task { await work() }
        await server.waitForRequests(expected)
        server.reply(result)
        await task.value
    }

    /// A model showing two pages, `a b` then `c d`, with more to come.
    private func twoPages(_ source: Source, account: @escaping @MainActor () -> MainTabLibraryAuthority? = { authority("one") }) async throws -> Model {
        let model = model(account: account)
        await answering(.success(try page(["a", "b"], hasMore: true, snapshot: "first"))) { await model.refresh(source) }
        await answering(.success(try page(["c", "d"], hasMore: true))) { await model.loadMore() }
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        return model
    }

    // MARK: - Collections and playlists

    func testAFailedRefreshKeepsTheTitlesAndTheirPaging() async throws {
        for kind in [LibraryCollectionKind.regular, .userCollections, .playlist] {
            let source = source(kind)
            let model = try await twoPages(source)

            let expected = server.requests.count + 1
            let refresh = Task { await model.refresh(source) }
            await server.waitForRequests(expected)
            XCTAssertEqual(server.requests.last, Request(offset: 0, snapshot: nil), "A refresh starts from the top")
            XCTAssertEqual(ids(model), ["a", "b", "c", "d"], "The titles stay while the new page is on its way")
            server.reply(.failure(URLError(.notConnectedToInternet)))
            await refresh.value

            XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
            XCTAssertNil(model.error, "The error page is for a page with nothing to show")
            XCTAssertTrue(model.hasMore)
            XCTAssertFalse(model.isLoading)

            await answering(.success(try page(["e"]))) { await model.loadMore() }
            XCTAssertEqual(server.requests.last, Request(offset: 4, snapshot: "first"), "Paging carries on from the kept titles")
            XCTAssertEqual(ids(model), ["a", "b", "c", "d", "e"])
            XCTAssertFalse(model.hasMore)
        }
    }

    func testARefreshSwapsInTheNewTitlesAndTheirPagingTogether() async throws {
        let source = source()
        let model = try await twoPages(source)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(3)
        server.reply(.success(try page(["z", "a", "b"], hasMore: true, snapshot: "second")))
        await server.waitForRequests(4)
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"], "Nothing changes until all of it has arrived")
        server.reply(.success(try page(["c", "d"], hasMore: true)))
        await refresh.value
        XCTAssertEqual(ids(model), ["z", "a", "b", "c", "d"])
        await answering(.success(try page(["e"]))) { await model.loadMore() }
        XCTAssertEqual(server.requests.last, Request(offset: 5, snapshot: "second"))
        XCTAssertEqual(ids(model), ["z", "a", "b", "c", "d", "e"])
    }

    /// Back from a title runs the refresh again, and the title opened may be
    /// well past the first page.
    func testARefreshReachesAsFarAsTheListWasPaged() async throws {
        let source = source()
        let model = try await twoPages(source)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(3)
        server.reply(.success(try page(["a", "b"], hasMore: true, snapshot: "second")))
        await server.waitForRequests(4)
        XCTAssertEqual(server.requests.suffix(2), [Request(offset: 0, snapshot: nil), Request(offset: 2, snapshot: "second")])
        server.reply(.success(try page(["c", "d"], hasMore: true)))
        await refresh.value
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        XCTAssertTrue(model.hasMore)
        XCTAssertEqual(server.requests.count, 4, "It stops where the viewer had got to")
        let cached = ResponseCache.shared.get(CacheKey.collectionItems(source.collectionId), as: CatalogResponse.self)
        XCTAssertEqual(cached?.items.map(\.contentId), ["a", "b"], "Only the first page is cached")
    }

    func testARefreshWhoseLaterPageFailsKeepsTheTitles() async throws {
        let source = source()
        let model = try await twoPages(source)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(3)
        server.reply(.success(try page(["z", "a"], hasMore: true, snapshot: "second")))
        await server.waitForRequests(4)
        server.reply(.failure(URLError(.timedOut)))
        await refresh.value
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        XCTAssertNil(model.error)
        await answering(.success(try page(["e"]))) { await model.loadMore() }
        XCTAssertEqual(server.requests.last, Request(offset: 4, snapshot: "first"), "Paging follows on from the kept titles")
    }

    func testARefreshThatComesBackEmptyEmptiesThePage() async throws {
        let source = source()
        let model = try await twoPages(source)
        await answering(.success(try page([]))) { await model.refresh(source) }
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.isLoading)
    }

    func testACancelledRefreshKeepsTheTitles() async throws {
        let source = source()
        let model = try await twoPages(source)
        for error in [CancellationError(), HTTPError.network(underlying: URLError(.cancelled))] as [Error] {
            let expected = server.requests.count + 1
            let refresh = Task { await model.refresh(source) }
            await server.waitForRequests(expected)
            await model.loadMore()
            refresh.cancel()
            server.reply(.failure(error))
            await refresh.value
            XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
            XCTAssertNil(model.error)
            XCTAssertFalse(model.isLoading)
            XCTAssertEqual(server.requests.count, expected, "The page wanted meanwhile isn't asked for once cancelled")
        }
        await answering(.success(try page(["e"]))) { await model.loadMore() }
        XCTAssertEqual(server.requests.last, Request(offset: 4, snapshot: "first"))
    }

    func testARefusedCollectionStopsShowingItsTitles() async throws {
        for status in [403, 404] {
            let source = source()
            let model = try await twoPages(source)
            await answering(.failure(HTTPError.http(statusCode: status, body: nil))) { await model.refresh(source) }
            XCTAssertTrue(model.items.isEmpty, "\(status)")
            XCTAssertEqual(model.error?.statusCode, status)
            XCTAssertNil(ResponseCache.shared.get(CacheKey.collectionItems(source.collectionId), as: CatalogResponse.self),
                         "Opening it again mustn't show them from the cache")
        }
    }

    func testARefusedLaterPageStopsShowingTheTitles() async throws {
        for status in [403, 404] {
            let source = source()
            let model = try await twoPages(source)
            await answering(.failure(HTTPError.http(statusCode: status, body: nil))) { await model.loadMore() }
            XCTAssertTrue(model.items.isEmpty, "\(status)")
            XCTAssertEqual(model.error?.statusCode, status)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(ResponseCache.shared.get(CacheKey.collectionItems(source.collectionId), as: CatalogResponse.self))
        }
    }

    func testARefusalAfterARefreshThatTimedOutStopsShowingTheTitles() async throws {
        let source = source()
        let model = try await twoPages(source)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(3)
        await model.loadMore()
        server.reply(.failure(URLError(.timedOut)))
        await server.waitForRequests(4)
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        server.reply(.failure(HTTPError.http(statusCode: 403, body: nil)))
        await refresh.value
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertEqual(model.error?.statusCode, 403)
        XCTAssertNil(ResponseCache.shared.get(CacheKey.collectionItems(source.collectionId), as: CatalogResponse.self))
    }

    func testALaterPageThatFailsOrIsPastTheEndKeepsTheTitles() async throws {
        let source = source()
        let model = try await twoPages(source)
        // Silo answers 400 when a collection changed under its cursor.
        for error in [URLError(.timedOut), HTTPError.http(statusCode: 400, body: nil)] as [Error] {
            await answering(.failure(error)) { await model.loadMore() }
            XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
            XCTAssertTrue(model.hasMore)
        }
        await answering(.success(try page([]))) { await model.loadMore() }
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        XCTAssertFalse(model.hasMore)
    }

    func testARefusedPageAskedForBeforeARefreshIsIgnored() async throws {
        let source = source()
        let model = try await twoPages(source)
        let more = Task { await model.loadMore() }
        await server.waitForRequests(3)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(4)
        server.reply(.failure(HTTPError.http(statusCode: 404, body: nil)))
        await more.value
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        server.reply(.success(try page(["z"])))
        await refresh.value
        XCTAssertEqual(ids(model), ["z"])
    }

    func testTheCachedFirstPageStaysAndPagesOnWhenTheServerCannotBeReached() async throws {
        let source = source()
        let model = model(cached: try page(["a", "b"], hasMore: true, snapshot: "cached"))
        await answering(.failure(URLError(.timedOut))) { await model.refresh(source) }
        XCTAssertEqual(ids(model), ["a", "b"])
        await answering(.success(try page(["c"]))) { await model.loadMore() }
        XCTAssertEqual(server.requests.last, Request(offset: 2, snapshot: "cached"))
    }

    func testAPageAskedForBeforeARefreshNeverJoinsTheNewTitles() async throws {
        let source = source()
        let model = try await twoPages(source)
        let more = Task { await model.loadMore() }
        await server.waitForRequests(3)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(4)

        // The older page answers first, while the refresh is still out.
        server.reply(.success(try page(["old"], hasMore: true)))
        await more.value
        XCTAssertEqual(ids(model), ["a", "b", "c", "d"])
        XCTAssertTrue(model.isLoading, "The refresh is still running")

        server.reply(.success(try page(["z"], hasMore: true, snapshot: "second")))
        // The grid was waiting for a page, so the new list's next one follows.
        await server.waitForRequests(5)
        XCTAssertEqual(server.requests.last, Request(offset: 1, snapshot: "second"))
        server.reply(.success(try page(["y"])))
        await refresh.value
        XCTAssertEqual(ids(model), ["z", "y"])
        XCTAssertFalse(model.isLoading)
    }

    func testMoreAskedForDuringARefreshIsAskedForOnceAfterIt() async throws {
        let source = source()
        let model = try await twoPages(source)
        let refresh = Task { await model.refresh(source) }
        await server.waitForRequests(3)
        await model.loadMore()
        await model.loadMore()
        XCTAssertEqual(server.requests.count, 3)

        server.reply(.failure(URLError(.timedOut)))
        await server.waitForRequests(4)
        XCTAssertEqual(server.requests.last, Request(offset: 4, snapshot: "first"))
        server.reply(.success(try page(["e"], hasMore: true)))
        await refresh.value
        XCTAssertEqual(ids(model), ["a", "b", "c", "d", "e"])
        XCTAssertEqual(server.requests.count, 4)
    }

    func testTheNewestOfTwoRefreshesWins() async throws {
        let source = source()
        let model = try await twoPages(source)
        let older = Task { await model.refresh(source) }
        await server.waitForRequests(3)
        let newer = Task { await model.refresh(source) }
        await server.waitForRequests(4)
        server.reply(.success(try page(["new"])), toNewest: true)
        await newer.value
        server.reply(.success(try page(["old"])))
        await older.value
        XCTAssertEqual(ids(model), ["new"])
        XCTAssertFalse(model.isLoading)
    }

    func testAnotherProfileNeverKeepsTheEarlierTitles() async throws {
        let source = source()
        var profile = "one"
        let model = try await twoPages(source, account: { Self.authority(profile) })

        // Switched while a refresh was out: neither its answer nor the titles stay.
        var expected = server.requests.count + 1
        let late = Task { await model.refresh(source) }
        await server.waitForRequests(expected)
        profile = "two"
        server.reply(.success(try page(["one's title"])))
        await late.value
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNotNil(model.error)

        await answering(.success(try page(["two's title"]))) { await model.refresh(source) }
        profile = "three"
        expected = server.requests.count + 1
        let next = Task { await model.refresh(source) }
        await server.waitForRequests(expected)
        XCTAssertTrue(model.items.isEmpty, "Cleared before the new profile's request answers")
        server.reply(.failure(URLError(.timedOut)))
        await next.value
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertNotNil(model.error)
    }

    // MARK: - Filtered Watchlist and Favourites

    #if os(iOS)
    func testAFailedReloadKeepsAFilteredListsTitles() async throws {
        let shown = try page(["a", "b"]).items
        let result = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { true }) {
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertEqual(result.items.map(\.contentId), ["a", "b"])
        XCTAssertNil(result.error)
    }

    func testAFilteredListWithNothingToKeepShowsTheError() async {
        let result = await SavedTitlesList.filteredTitles(shown: [], isSameAccount: { true }) {
            throw URLError(.notConnectedToInternet)
        }
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertNotNil(result.error)
    }

    func testAFilteredListTakesTheServersAnswerEvenWhenItIsEmpty() async throws {
        let shown = try page(["a"]).items
        let result = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { true }) { [] }
        XCTAssertTrue(result.items.isEmpty)
        XCTAssertNil(result.error)
    }

    func testARefusalOrAnotherAccountClearsAFilteredList() async throws {
        let shown = try page(["a"]).items
        for status in [403, 404] {
            let refused = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { true }) {
                throw HTTPError.http(statusCode: status, body: nil)
            }
            XCTAssertTrue(refused.items.isEmpty)
            XCTAssertEqual(refused.error?.statusCode, status)
        }
        let failed = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { false }) {
            throw URLError(.timedOut)
        }
        XCTAssertTrue(failed.items.isEmpty)
        let late = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { false }) { shown }
        XCTAssertTrue(late.items.isEmpty)
        XCTAssertNotNil(late.error)
    }
    #endif
}
