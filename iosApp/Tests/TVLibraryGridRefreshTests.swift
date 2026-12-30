#if os(tvOS)
import XCTest
@testable import VividTV

/// A grid opened again paints its cached page 1, then fetches it once more
/// so titles added since show up, without disturbing a grid that has paged.
@MainActor
final class TVLibraryGridRefreshTests: XCTestCase {
    // Appended to by the tests and cleared in tearDown, all on the main
    // thread; tearDown overrides a nonisolated method.
    nonisolated(unsafe) private var libraryIds: [Int] = []

    override func tearDown() {
        // XCTest calls setUp and tearDown on the main thread, but they
        // override nonisolated methods, so they can't be marked @MainActor.
        let ids = libraryIds
        MainActor.assumeIsolated {
            for id in ids {
                ResponseCache.shared.removeAll(withPrefix: "tvlibrary:\(id):")
                BrowsePrefsStore.shared.clearState(libraryId: id, mediaScope: "movie")
            }
        }
        libraryIds = []
        super.tearDown()
    }

    private func library(_ id: Int) -> Int {
        libraryIds.append(id)
        return id
    }

    private func page(_ ids: [String], snapshot: String = "s", hasMore: Bool = false) throws -> CatalogResponse {
        let items = ids.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)"}"# }
        let json = #"{"items":[\#(items.joined(separator: ","))],"has_more":\#(hasMore),"snapshot":"\#(snapshot)"}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CatalogResponse.self, from: Data(json.utf8))
    }

    /// Opens the library once so its page 1 is in the response cache.
    private func seedCache(libraryId: Int, _ response: CatalogResponse) async {
        let first = TVLibraryGridViewModel(libraryId: libraryId, libraryType: "movies") { _ in response }
        await first.loadInitial()
        XCTAssertEqual(first.items.map(\.contentId), response.items.map(\.contentId))
        XCTAssertTrue(first.hasRequestedFirstPage)
    }

    /// The answer can be from before a change saved while it was on its way.
    func testAChangeSavedDuringTheRefreshOutlivesItsAnswer() async throws {
        let id = library(990_111)
        let json = #"{"items":[{"content_id":"a","type":"movie","title":"a","user_state":{"played":false,"is_favorite":false,"in_watchlist":false}}],"has_more":false}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(CatalogResponse.self, from: Data(json.utf8))
        await seedCache(libraryId: id, response)
        var opened: TVLibraryGridViewModel?
        let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { _ in
            opened?.apply(TVTitleStateChange(contentId: "a", isFavorite: true))
            opened?.apply(TVTitleStateChange(contentId: "a", inWatchlist: true))
            return response
        }
        opened = model
        await model.refreshFirstPage()
        XCTAssertEqual(model.items.first?.userState, MediaItemUserState(isFavorite: true, inWatchlist: true))
        opened = nil
    }

    /// Titles marked while Unwatched is on leave the server's list, so the
    /// next page starts that much earlier instead of skipping as many.
    func testMarkingTitlesUnderAWatchedFilterDoesntSkipAny() async throws {
        let id = library(990_131)
        func page(_ ids: [String], hasMore: Bool) throws -> CatalogResponse {
            let state = #""user_state":{"played":false,"is_favorite":false,"in_watchlist":false}"#
            let items = ids.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)",\#(state)}"# }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(CatalogResponse.self, from: Data(
                #"{"items":[\#(items.joined(separator: ","))],"has_more":\#(hasMore)}"#.utf8))
        }
        let first = try page(["a", "b", "c"], hasMore: true), next = try page(["c", "d"], hasMore: false)
        var offsets: [String] = []
        let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { query in
            offsets.append(query["offset"] ?? "")
            return query["offset"] == "0" ? first : next
        }
        var unwatched = CatalogFilterState.none
        unwatched.watchStatus = .unwatched
        await model.applyFilter(unwatched)
        model.apply(TVTitleStateChange(contentId: "a", played: true))
        model.apply(TVTitleStateChange(contentId: "b", played: true))
        model.apply(TVTitleStateChange(contentId: "b", played: false))
        await model.loadMoreIfNeeded()
        XCTAssertEqual(offsets, ["0", "2"], "only a, which stayed marked, has left")
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c", "d"], "and a repeat shows once")
    }

    /// A mark saved while page 1 is read again, or while the next page is on
    /// its way, still moves where the next page starts.
    func testATitleMarkedWhileAPageLoadsDoesntSkipOne() async throws {
        func page(_ ids: [String], hasMore: Bool) throws -> CatalogResponse {
            let state = #""user_state":{"played":false,"is_favorite":false,"in_watchlist":false}"#
            let items = ids.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)",\#(state)}"# }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(CatalogResponse.self, from: Data(
                #"{"items":[\#(items.joined(separator: ","))],"has_more":\#(hasMore)}"#.utf8))
        }
        let first = try page(["a", "b", "c"], hasMore: true), next = try page(["c", "d"], hasMore: false)
        for (index, status) in [CatalogFilterState.WatchStatus.unwatched, .inProgress].enumerated() {
            for marksDuringRefresh in [true, false] {
                let id = library(990_132 + index * 2 + (marksDuringRefresh ? 0 : 1))
                var offsets: [String] = []
                var marked: TVLibraryGridViewModel?
                let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { query in
                    let offset = query["offset"] ?? ""
                    offsets.append(offset)
                    if marksDuringRefresh == (offset == "0") {
                        marked?.apply(TVTitleStateChange(contentId: "a", played: true))
                    }
                    return offset == "0" ? first : next
                }
                var filter = CatalogFilterState.none
                filter.watchStatus = status
                await model.applyFilter(filter)
                offsets = []
                marked = model
                if marksDuringRefresh { await model.refreshFirstPage() }
                await model.loadMoreIfNeeded()
                marked = nil
                let label = "\(status), during refresh: \(marksDuringRefresh)"
                XCTAssertEqual(offsets, marksDuringRefresh ? ["0", "2"] : ["3", "2"], label)
                XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c", "d"], label)
                XCTAssertEqual(model.items.first?.userState?.played, true, label)
                XCTAssertFalse(model.isLoading, label)
            }
        }
    }

    func testReopenedGridShowsNewTitlesAndPagesFromTheFreshSnapshot() async throws {
        let id = library(990_101)
        await seedCache(libraryId: id, try page(["a", "b"], snapshot: "old", hasMore: true))
        let fresh = try page(["new", "a", "b"], snapshot: "fresh", hasMore: true)
        let next = try page(["c"], snapshot: "fresh")
        var queries: [[String: String]] = []
        let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { query in
            queries.append(query)
            return query["offset"] == "0" ? fresh : next
        }

        // Reopening paints the cached page without asking the server.
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])
        XCTAssertFalse(model.hasRequestedFirstPage)
        XCTAssertTrue(queries.isEmpty)

        await model.refreshFirstPage()
        XCTAssertEqual(model.items.map(\.contentId), ["new", "a", "b"])
        XCTAssertEqual(queries.count, 1)
        XCTAssertEqual(queries.first?["offset"], "0")
        XCTAssertNil(queries.first?["snapshot"])
        XCTAssertTrue(model.hasRequestedFirstPage)
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isLoading)

        // Later pages are fenced to the new snapshot, not the cached one.
        await model.loadMoreIfNeeded()
        XCTAssertEqual(queries.last?["snapshot"], "fresh")
        XCTAssertEqual(queries.last?["offset"], "3")
        XCTAssertEqual(model.items.map(\.contentId), ["new", "a", "b", "c"])

        // The next visit paints the refreshed page.
        let reopened = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(reopened.items.map(\.contentId), ["new", "a", "b"])
    }

    func testFailedOrCancelledRefetchKeepsTheCachedPageAndCountsAsTried() async throws {
        let failures: [Error] = [URLError(.notConnectedToInternet), CancellationError()]
        for (offset, failure) in failures.enumerated() {
            let id = library(990_201 + offset)
            await seedCache(libraryId: id, try page(["a", "b"]))
            let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { _ in throw failure }

            await model.refreshFirstPage()
            XCTAssertEqual(model.items.map(\.contentId), ["a", "b"], "\(failure)")
            XCTAssertNil(model.error, "\(failure)")
            // Set, so returning from a title doesn't try again and shift the grid.
            XCTAssertTrue(model.hasRequestedFirstPage, "\(failure)")
            XCTAssertFalse(model.isRefreshing, "\(failure)")
            XCTAssertFalse(model.isLoading, "\(failure)")
        }
    }

    func testRefetchLeavesAGridThatHasPagedAlone() async throws {
        let id = library(990_301)
        let first = try page(["a", "b"], hasMore: true)
        let second = try page(["c"])
        var requests = 0
        let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { query in
            requests += 1
            return query["offset"] == "0" ? first : second
        }
        await model.loadInitial()
        await model.loadMoreIfNeeded()
        XCTAssertEqual(requests, 2)

        await model.refreshFirstPage()
        XCTAssertEqual(requests, 2)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
    }

    /// The grid isn't loaded again on coming back from a title, so a change
    /// made on its page is marked on the card, and nothing else moves.
    func testAChangeMadeOnATitlesPageIsMarkedInPlace() async throws {
        let json = #"""
            {"items":[
            {"content_id":"a","type":"movie","title":"a","user_state":{"played":false,"is_favorite":true,"in_watchlist":false}},
            {"content_id":"b","type":"movie","title":"b","user_state":{"played":true,"is_favorite":false,"in_watchlist":false}},
            {"content_id":"c","type":"movie","title":"c"}
            ],"has_more":true}
            """#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let first = try decoder.decode(CatalogResponse.self, from: Data(json.utf8))
        var requests = 0
        let model = TVLibraryGridViewModel(libraryId: library(990_601), libraryType: "movies") { _ in
            requests += 1
            return first
        }
        await model.loadInitial()

        model.apply(TVTitleStateChange(contentId: "a", played: true))
        model.apply(TVTitleStateChange(contentId: "a", inWatchlist: true))
        model.apply(TVTitleStateChange(contentId: "b", played: false))
        model.apply(TVTitleStateChange(contentId: "c", played: true))
        model.apply(TVTitleStateChange(contentId: "elsewhere", played: true))
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
        XCTAssertEqual(model.items[0].userState, MediaItemUserState(played: true, isFavorite: true, inWatchlist: true))
        XCTAssertEqual(model.items[1].userState, MediaItemUserState())
        XCTAssertNil(model.items[2].userState, "The server gives this one no state to change")
        XCTAssertEqual(requests, 1)
        XCTAssertTrue(model.hasMore)
    }

    func testSortKeepsTheLetterAndAllRestoresTitleAscending() async throws {
        let response = try page(["a"])
        var query: [String: String] = [:]
        let model = TVLibraryGridViewModel(libraryId: library(990_501), libraryType: "movies") {
            query = $0
            return response
        }
        await model.setSort(.year)
        await model.jumpToPrefix("A")
        XCTAssertEqual(model.filter.sort, .title)
        XCTAssertEqual(model.filter.effectiveOrder, .asc)

        await model.setSort(.year)
        XCTAssertEqual(query["name_prefix"], "A")
        let order = model.filter.effectiveOrder
        await model.setSort(.year)
        XCTAssertEqual(model.filter.effectiveOrder, order.flipped)
        XCTAssertEqual(query["name_prefix"], "A")

        await model.jumpToPrefix(nil)
        XCTAssertNil(query["name_prefix"])
        XCTAssertEqual(model.filter.sort, .title)
        XCTAssertEqual(model.filter.effectiveOrder, .asc)
    }

    func testLaterPageWaitsForRetryAndReusesTheOffsetAndSnapshot() async throws {
        let first = try page(["a", "b"], snapshot: "original", hasMore: true)
        let next = try page(["c"])
        var queries: [[String: String]] = []
        let model = TVLibraryGridViewModel(libraryId: library(990_502), libraryType: "movies") { query in
            queries.append(query)
            if queries.count == 1 { return first }
            if queries.count < 4 { throw URLError(.timedOut) }
            return next
        }
        await model.loadInitial()
        await model.loadMoreIfNeeded()
        XCTAssertTrue(model.loadMoreFailed)
        XCTAssertTrue(model.hasMore)
        XCTAssertNil(model.error)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])
        await model.loadMoreIfNeeded()
        XCTAssertEqual(queries.count, 2, "Focus near the end must not trigger another request")

        await model.loadMoreIfNeeded(retry: true)
        XCTAssertTrue(model.loadMoreFailed)
        await model.loadMoreIfNeeded(retry: true)
        XCTAssertEqual(queries.dropFirst().map { $0["offset"] }, ["2", "2", "2"])
        XCTAssertEqual(queries.dropFirst().map { $0["snapshot"] }, ["original", "original", "original"])
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertFalse(model.hasMore)
    }

    func testChangingTheLetterDropsThePreviousPageFailure() async throws {
        let first = try page(["a"], hasMore: true)
        let model = TVLibraryGridViewModel(libraryId: library(990_503), libraryType: "movies") { query in
            if query["offset"] == "0" { return first }
            throw URLError(.timedOut)
        }
        await model.loadInitial()
        await model.loadMoreIfNeeded()
        XCTAssertTrue(model.loadMoreFailed)
        await model.jumpToPrefix("A")
        XCTAssertFalse(model.loadMoreFailed)
    }

    func testSortChangeDuringRefetchWins() async throws {
        let id = library(990_401)
        await seedCache(libraryId: id, try page(["a", "b"]))
        let sorted = try page(["sorted"])
        let started = expectation(description: "Refetch started")
        var pending: CheckedContinuation<CatalogResponse, Error>?
        var requests = 0
        let model = TVLibraryGridViewModel(libraryId: id, libraryType: "movies") { _ in
            requests += 1
            if requests > 1 { return sorted }
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                started.fulfill()
            }
        }

        let refetch = Task { await model.refreshFirstPage() }
        await fulfillment(of: [started], timeout: 2)
        await model.setSort(model.filter.sort == .title ? .year : .title)
        XCTAssertEqual(model.items.map(\.contentId), ["sorted"])

        // The superseded refetch lands late and must not replace the new order.
        pending?.resume(returning: try page(["stale"]))
        await refetch.value
        XCTAssertEqual(model.items.map(\.contentId), ["sorted"])
        XCTAssertFalse(model.isRefreshing)
        XCTAssertFalse(model.isLoading)
    }

    func testSortAndFilterChangesClearALaterPageFailure() async throws {
        let first = try page(["a"], hasMore: true)
        let model = TVLibraryGridViewModel(libraryId: library(990_504), libraryType: "movies") { query in
            if query["offset"] == "0" { return first }
            throw URLError(.timedOut)
        }
        await model.loadInitial()
        await model.loadMoreIfNeeded()
        XCTAssertTrue(model.loadMoreFailed)
        await model.setSort(.year)
        XCTAssertFalse(model.loadMoreFailed)

        await model.loadMoreIfNeeded()
        XCTAssertTrue(model.loadMoreFailed)
        var filter = model.filter
        filter.genres = ["Comedy"]
        await model.applyFilter(filter)
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertEqual(model.items.map(\.contentId), ["a"])
    }
}
#endif
