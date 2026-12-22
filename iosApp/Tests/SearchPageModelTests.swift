import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Search's title results: which answer is shown when queries overlap, the
/// wait before a typed query is sent, paging, the type filter and failures.
/// The people row has its own tests in `PersonSearchTests`.
///
/// The catalogue is a stand-in, and the other-profiles setting is one of the
/// test's own over a throwaway defaults suite, turned off, so no saved
/// profile is searched and the app's setting is never read or changed.
@MainActor
final class SearchPageModelTests: XCTestCase {
    /// Three-letter queries have no pieces or hyphen splits, and nothing in
    /// a library index starts with them, so only the stand-in is asked.
    private let firstQuery = "qzx"
    private let secondQuery = "qzv"

    // MARK: Overlapping queries

    func testAnAnswerForAReplacedQueryIsDropped() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        model.query = secondQuery
        let second = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 2 }

        catalogue.answer(0, with: try Self.page(["stale"]))
        await first.value
        XCTAssertEqual(model.results.map(\.contentId), [], "the replaced query's titles never land")
        XCTAssertEqual(model.searchedQuery, "", "nothing has been shown yet")
        XCTAssertFalse(model.hasSearched)
        XCTAssertTrue(model.isSearching, "the newer query is still out")

        catalogue.answer(1, with: try Self.page(["current"]))
        await second.value
        XCTAssertEqual(model.results.map(\.contentId), ["current"])
        XCTAssertEqual(model.searchedQuery, secondQuery)
        XCTAssertTrue(model.hasSearched)
        XCTAssertFalse(model.isSearching)
    }

    func testAFailureForAReplacedQueryShowsNoError() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        model.query = secondQuery
        let second = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 2 }

        catalogue.fail(0, with: URLError(.notConnectedToInternet))
        await first.value
        XCTAssertNil(model.error)

        catalogue.answer(1, with: try Self.page(["current"]))
        await second.value
        XCTAssertNil(model.error)
        XCTAssertEqual(model.results.map(\.contentId), ["current"])
    }

    func testTheShownQueryStaysUntilTheNewQuerysResultsAreShown() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        catalogue.answer(0, with: try Self.page(["first"]))
        await first.value
        XCTAssertEqual(model.searchedQuery, firstQuery)

        model.query = secondQuery
        let second = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 2 }
        XCTAssertEqual(model.searchedQuery, firstQuery, "the titles on screen still came from the first query")
        XCTAssertEqual(model.results.map(\.contentId), ["first"])

        catalogue.answer(1, with: try Self.page(["second"]))
        await second.value
        XCTAssertEqual(model.searchedQuery, secondQuery)
        XCTAssertEqual(model.results.map(\.contentId), ["second"])
    }

    func testACancelledSearchShowsNothing() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let search = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        search.cancel()
        catalogue.answer(0, with: try Self.page(["late"]))
        await search.value

        XCTAssertEqual(model.results.map(\.contentId), [])
        XCTAssertFalse(model.hasSearched)
        XCTAssertNil(model.error)
    }

    // MARK: Typing

    func testTypingSendsOnlyTheLastQueryAfterTheWait() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)
        let clock = ContinuousClock()

        model.query = firstQuery
        model.queryDidChange()
        model.query = secondQuery
        let typed = clock.now
        model.queryDidChange()
        XCTAssertEqual(catalogue.requests.count, 0, "nothing is sent while the person is still typing")

        await waitUntil { catalogue.requests.count == 1 }
        // The wait is 300 ms; a little slack for the clock reads.
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(catalogue.arrivals.first) - typed, .milliseconds(280),
                                    "the query waits before it's sent")
        catalogue.answer(0, with: try Self.page(["typed"]))
        await waitUntil { !model.isSearching }
        // Long enough for the first query's wait to have ended too.
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(catalogue.requests.map { $0["q"] }, [secondQuery])
        XCTAssertEqual(model.results.map(\.contentId), ["typed"])
    }

    func testClearingTheFieldResetsAtOnceAndDropsTheAnswerStillOut() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        catalogue.answer(0, with: try Self.page(["first"], hasMore: true, total: 9))
        await first.value
        XCTAssertTrue(model.hasMore)

        model.query = secondQuery
        let second = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 2 }
        model.query = "   "
        model.queryDidChange()

        XCTAssertTrue(model.isQueryBlank)
        XCTAssertEqual(model.results.map(\.contentId), [])
        XCTAssertEqual(model.searchedQuery, "")
        XCTAssertFalse(model.hasSearched)
        XCTAssertFalse(model.hasMore)
        XCTAssertFalse(model.isSearching)
        XCTAssertEqual(model.displayedTotal, 0)

        catalogue.answer(1, with: try Self.page(["late"]))
        await second.value
        XCTAssertEqual(model.results.map(\.contentId), [], "an answer after the field was cleared never lands")
        XCTAssertFalse(model.hasSearched)
        XCTAssertEqual(catalogue.requests.count, 2, "a blank field sends nothing")
    }

    // MARK: Pages

    func testLoadMoreContinuesFromTheServersOffsetAndAddsOnlyNewTitles() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = " \(firstQuery) "
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        // A person card is counted in the server's offset but never shown.
        catalogue.answer(0, with: try Self.page(["a", "b"], unsupported: ["person"], hasMore: true, total: 5))
        await first.value
        XCTAssertEqual(catalogue.requests[0], [
            "source": "query", "q": firstQuery, "limit": "60", "offset": "0", "type": "video",
        ])
        XCTAssertEqual(model.results.map(\.contentId), ["a", "b"])
        XCTAssertTrue(model.hasMore)
        XCTAssertEqual(model.displayedTotal, 5, "the server's total while more pages remain")

        let more = Task { await model.loadMore() }
        await waitUntil { catalogue.requests.count == 2 }
        XCTAssertEqual(catalogue.requests[1]["offset"], "3")
        XCTAssertEqual(catalogue.requests[1]["q"], firstQuery)
        catalogue.answer(1, with: try Self.page(["b", "c"], hasMore: false, total: 5))
        await more.value

        XCTAssertEqual(model.results.map(\.contentId), ["a", "b", "c"], "a title already shown isn't added twice")
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.displayedTotal, 3, "the shown count once every page is in")
    }

    func testLoadMoreDoesNothingWithoutMorePagesWhileAPageIsOutOrForOtherText() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        await model.loadMore()
        XCTAssertEqual(catalogue.requests.count, 0, "nothing has been searched yet")

        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        catalogue.answer(0, with: try Self.page(["a"], hasMore: true, total: 4))
        await first.value

        // New text waiting out the debounce: the shown titles' next page
        // doesn't belong to it.
        model.query = secondQuery
        await model.loadMore()
        XCTAssertEqual(catalogue.requests.count, 1)

        model.query = firstQuery
        let more = Task { await model.loadMore() }
        await waitUntil { catalogue.requests.count == 2 }
        await model.loadMore()
        XCTAssertEqual(catalogue.requests.count, 2, "the next page is already being loaded")
        catalogue.answer(1, with: try Self.page(["b"], hasMore: false))
        await more.value

        await model.loadMore()
        XCTAssertEqual(catalogue.requests.count, 2, "the last page has been shown")
        XCTAssertEqual(model.results.map(\.contentId), ["a", "b"])
    }

    func testANextPageForAReplacedQueryIsDropped() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        catalogue.answer(0, with: try Self.page(["a"], hasMore: true, total: 4))
        await first.value

        let more = Task { await model.loadMore() }
        await waitUntil { catalogue.requests.count == 2 }
        model.query = secondQuery
        let second = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 3 }

        catalogue.answer(1, with: try Self.page(["old-page-two"], hasMore: true, total: 4))
        await more.value
        XCTAssertEqual(model.results.map(\.contentId), ["a"], "the old query's next page never lands")

        catalogue.answer(2, with: try Self.page(["new"]))
        await second.value
        XCTAssertEqual(model.results.map(\.contentId), ["new"])
        XCTAssertEqual(catalogue.requests[2]["offset"], "0")
    }

    // MARK: Type

    func testChangingTheTypeSearchesAgainForThatTypeAndDropsTheOldTypesAnswer() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        await model.mediaTypeDidChange()
        XCTAssertEqual(catalogue.requests.count, 0, "a blank field searches nothing")

        model.query = firstQuery
        let all = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        model.mediaType = .movie
        let movies = Task { await model.mediaTypeDidChange() }
        await waitUntil { catalogue.requests.count == 2 }
        XCTAssertEqual(catalogue.requests.map { $0["type"] }, ["video", "movie"])

        catalogue.answer(0, with: try Self.page(["a-series"]))
        await all.value
        XCTAssertEqual(model.results.map(\.contentId), [])

        catalogue.answer(1, with: try Self.page(["a-movie"]))
        await movies.value
        XCTAssertEqual(model.results.map(\.contentId), ["a-movie"])
    }

    // MARK: Failures

    func testAFailedSearchShowsTheErrorAndClearsTheLastQuerysTitles() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        catalogue.answer(0, with: try Self.page(["first"], hasMore: true, total: 7))
        await first.value

        model.query = secondQuery
        let second = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 2 }
        XCTAssertNil(model.error)
        catalogue.fail(1, with: URLError(.notConnectedToInternet))
        await second.value

        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.results.map(\.contentId), [], "the last query's titles don't stay under a failed one")
        XCTAssertFalse(model.hasMore)
        XCTAssertEqual(model.displayedTotal, 0)
        XCTAssertTrue(model.hasSearched)
        XCTAssertFalse(model.isSearching)

        // Searching again clears the error.
        let retry = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 3 }
        XCTAssertNil(model.error)
        catalogue.answer(2, with: try Self.page(["second"]))
        await retry.value
        XCTAssertEqual(model.results.map(\.contentId), ["second"])
    }

    func testAFailedNextPageKeepsTheShownTitlesAndCanBeAskedForAgain() async throws {
        let catalogue = SearchTestCatalogue()
        let model = makeModel(catalogue)

        model.query = firstQuery
        let first = Task { await model.search(reset: true) }
        await waitUntil { catalogue.requests.count == 1 }
        catalogue.answer(0, with: try Self.page(["a"], hasMore: true, total: 2))
        await first.value

        let failing = Task { await model.loadMore() }
        await waitUntil { catalogue.requests.count == 2 }
        catalogue.fail(1, with: URLError(.timedOut))
        await failing.value
        XCTAssertNotNil(model.error)
        XCTAssertEqual(model.results.map(\.contentId), ["a"])
        XCTAssertTrue(model.loadMoreFailed)
        XCTAssertFalse(model.showingSavedResults)
        XCTAssertTrue(model.hasMore, "the page can be asked for again")
        XCTAssertFalse(model.isSearching)

        let again = Task { await model.loadMore() }
        await waitUntil { catalogue.requests.count == 3 }
        XCTAssertEqual(catalogue.requests[2]["offset"], "1", "the same page, not the one after")
        catalogue.answer(2, with: try Self.page(["b"], hasMore: false, total: 2))
        await again.value
        XCTAssertNil(model.error)
        XCTAssertEqual(model.results.map(\.contentId), ["a", "b"])
    }

    // MARK: Helpers

    private func makeModel(_ catalogue: SearchTestCatalogue) -> SearchViewModel {
        let suiteName = "SearchPageModelTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suiteName) }
        let otherProfiles = OtherProfileSearchSettings(defaults: suite)
        otherProfiles.isEnabled = false
        return SearchViewModel(
            fetchCatalog: { try await catalogue.hold($0) },
            fetchPeople: { _ in [] },
            otherProfileSettings: otherProfiles
        )
    }

    private func waitUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func page(_ ids: [String], unsupported: [String] = [], hasMore: Bool = false,
                             total: Int? = nil) throws -> CatalogResponse {
        let movies = ids.map { #"{"contentId":"\#($0)","type":"movie","title":"Title \#($0)"}"# }
        let others = unsupported.map { #"{"contentId":"\#($0)","type":"person","title":"Person \#($0)"}"# }
        let totalField = total.map { #","total":\#($0)"# } ?? ""
        return try JSONDecoder().decode(CatalogResponse.self, from: Data("""
        {"items":[\((movies + others).joined(separator: ","))],"hasMore":\(hasMore)\(totalField)}
        """.utf8))
    }
}

/// Catalogue requests that stay open until the test answers them, in the
/// order they were sent. An answer given before its request arrives is kept
/// for it, so a slow run can't leave a search waiting for ever.
@MainActor
private final class SearchTestCatalogue {
    private(set) var requests: [[String: String]] = []
    /// When each request arrived, in the same order.
    private(set) var arrivals: [ContinuousClock.Instant] = []
    private var waiting: [Int: CheckedContinuation<CatalogResponse, Error>] = [:]
    private var early: [Int: Result<CatalogResponse, Error>] = [:]

    func hold(_ query: [String: String]) async throws -> CatalogResponse {
        let index = requests.count
        requests.append(query)
        arrivals.append(ContinuousClock.now)
        if let reply = early.removeValue(forKey: index) { return try reply.get() }
        return try await withCheckedThrowingContinuation { waiting[index] = $0 }
    }

    func answer(_ index: Int, with page: CatalogResponse) {
        reply(index, .success(page))
    }

    func fail(_ index: Int, with error: Error) {
        reply(index, .failure(error))
    }

    private func reply(_ index: Int, _ result: Result<CatalogResponse, Error>) {
        if let continuation = waiting.removeValue(forKey: index) {
            continuation.resume(with: result)
        } else {
            early[index] = result
        }
    }
}
