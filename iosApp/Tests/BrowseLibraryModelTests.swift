import XCTest
@testable import Vivid

/// Browse works out a library's kind from what it's given, or from the
/// cached library list, without going to the network. Its pages show each
/// title once, and a failed request for more can be tried again.
@MainActor
final class BrowseLibraryModelTests: XCTestCase {
    // Appended to by the tests and cleared in tearDown, all on the main
    // thread; tearDown overrides a nonisolated method.
    nonisolated(unsafe) private var libraryIds: [Int] = []

    override func tearDown() {
        // XCTest calls setUp and tearDown on the main thread, but they
        // override nonisolated methods, so they can't be marked @MainActor.
        let ids = libraryIds
        MainActor.assumeIsolated {
            ResponseCache.shared.remove(CacheKey.userLibraries)
            for id in ids {
                ResponseCache.shared.remove(
                    CacheKey.browse(libraryId: id, filterKey: CatalogFilterState.none.cacheKeyFragment)
                )
            }
        }
        libraryIds = []
        super.tearDown()
    }

    private func library(_ id: Int) -> Int {
        libraryIds.append(id)
        return id
    }

    private func page(_ ids: [String], hasMore: Bool = false) throws -> CatalogResponse {
        let items = ids.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)"}"# }
        let json = #"{"items":[\#(items.joined(separator: ","))],"has_more":\#(hasMore)}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CatalogResponse.self, from: Data(json.utf8))
    }

    /// A model on its first page, with `nextPages` answering each request
    /// for more by its offset.
    private func pagedModel(
        libraryId: Int,
        first: CatalogResponse,
        nextPages: @escaping (_ offset: String) throws -> CatalogResponse
    ) async -> BrowseView.Model {
        let model = BrowseView.Model(
            fetchFirstPage: { _, _ in first },
            fetchPage: { query in try nextPages(query["offset"] ?? "") }
        )
        await model.configure(libraryId: libraryId, libraryType: "movies")
        await model.load(reset: true)
        return model
    }

    /// Titles marked while Unwatched is on leave the server's list, so the
    /// next page starts that much earlier instead of skipping as many.
    func testMarkingTitlesUnderAWatchedFilterDoesntSkipAny() async throws {
        let id = library(990_231)
        defer { BrowsePrefsStore.shared.clearState(libraryId: id) }
        var offsets: [String] = []
        let first = try page(["a", "b", "c"], hasMore: true), next = try page(["c", "d"])
        let model = await pagedModel(libraryId: id, first: first) { offset in
            offsets.append(offset)
            return next
        }
        var unwatched = CatalogFilterState.none
        unwatched.watchStatus = .unwatched
        await model.apply(unwatched)
        model.titleWasMarked("a", played: true)
        model.titleWasMarked("b", played: true)
        model.titleWasMarked("b", played: false)
        model.titleWasMarked("elsewhere", played: true)
        await model.load(reset: false)
        XCTAssertEqual(offsets, ["59"], "only a, which stayed marked, has left")
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c", "d"], "and a repeat shows once")
    }

    /// A mark saved while the next page is on its way moves that page's
    /// start, so it's asked for again. In Progress loses the title too.
    func testATitleMarkedWhileAPageLoadsDoesntSkipOne() async throws {
        for (index, status) in [CatalogFilterState.WatchStatus.unwatched, .inProgress].enumerated() {
            let id = library(990_233 + index)
            defer { BrowsePrefsStore.shared.clearState(libraryId: id) }
            var offsets: [String] = []
            var marked: BrowseView.Model?
            let first = try page(["a", "b"], hasMore: true)
            let late = try page(["d"]), next = try page(["c", "d"])
            let model = await pagedModel(libraryId: id, first: first) { offset in
                offsets.append(offset)
                guard offsets.count == 1 else { return next }
                marked?.titleWasMarked("a", played: true)
                return late
            }
            var filter = CatalogFilterState.none
            filter.watchStatus = status
            await model.apply(filter)
            marked = model
            await model.load(reset: false)
            marked = nil
            XCTAssertEqual(offsets, ["60", "59"], "\(status)")
            XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c", "d"], "\(status)")
            XCTAssertFalse(model.isLoading)
        }
    }

    /// Marked and taken back while the page was on its way: the page can be
    /// from in between, so it's asked for again.
    func testAMarkTakenBackWhileAPageLoadsAsksAgain() async throws {
        let id = library(990_235)
        defer { BrowsePrefsStore.shared.clearState(libraryId: id) }
        var offsets: [String] = []
        var marked: BrowseView.Model?
        let first = try page(["a", "b"], hasMore: true), empty = try page([]), next = try page(["c"])
        let model = await pagedModel(libraryId: id, first: first) { offset in
            offsets.append(offset)
            guard offsets.count == 1 else { return next }
            marked?.titleWasMarked("a", played: true)
            marked?.titleWasMarked("a", played: false)
            return empty
        }
        var filter = CatalogFilterState.none
        filter.watchStatus = .unwatched
        await model.apply(filter)
        marked = model
        await model.load(reset: false)
        marked = nil
        XCTAssertEqual(offsets, ["60", "60"])
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
    }

    func testMarkingTitlesWithoutAWatchedFilterPagesAsBefore() async throws {
        var offsets: [String] = []
        let next = try page(["d"])
        let model = await pagedModel(libraryId: library(990_232), first: try page(["a", "b"], hasMore: true)) { offset in
            offsets.append(offset)
            return next
        }
        model.titleWasMarked("a", played: true)
        await model.load(reset: false)
        XCTAssertEqual(offsets, ["60"])
    }

    func testFailedLoadMoreOffersARetryThatAsksForTheSamePage() async throws {
        var offsets: [String] = []
        var failures = 1
        let next = try page(["c"])
        let model = await pagedModel(libraryId: library(990_201), first: try page(["a", "b"], hasMore: true)) { offset in
            offsets.append(offset)
            if failures > 0 {
                failures -= 1
                throw URLError(.timedOut)
            }
            return next
        }
        XCTAssertFalse(model.loadMoreFailed)

        await model.load(reset: false)
        XCTAssertTrue(model.loadMoreFailed)
        XCTAssertTrue(model.hasMore, "The page is still there to ask for")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.error, "Titles on screen stay; the page error is for an empty library")
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])

        await model.load(reset: false)
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
        XCTAssertEqual(offsets, ["60", "60"])
        XCTAssertFalse(model.hasMore)
    }

    func testReloadingClearsAFailedLoadMore() async throws {
        let model = await pagedModel(libraryId: library(990_202), first: try page(["a"], hasMore: true)) { _ in
            throw URLError(.timedOut)
        }
        await model.load(reset: false)
        XCTAssertTrue(model.loadMoreFailed)
        await model.load(reset: true)
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertEqual(model.items.map(\.contentId), ["a"])
    }

    func testAFailedReloadKeepsTheRetryForAFailedLoadMore() async throws {
        var reloadFails = false
        let first = try page(["a"], hasMore: true)
        let model = BrowseView.Model(
            fetchFirstPage: { _, _ in
                if reloadFails { throw URLError(.notConnectedToInternet) }
                return first
            },
            fetchPage: { _ in throw URLError(.notConnectedToInternet) }
        )
        await model.configure(libraryId: library(990_206), libraryType: "movies")
        await model.load(reset: true)
        await model.load(reset: false)
        XCTAssertTrue(model.loadMoreFailed)

        reloadFails = true
        await model.load(reset: true)
        XCTAssertTrue(model.loadMoreFailed, "The page is still missing, so the retry stays")
        XCTAssertTrue(model.hasMore)
        XCTAssertEqual(model.items.map(\.contentId), ["a"])
    }

    func testTitlesRepeatedAcrossPagesAreShownOnce() async throws {
        let next = try page(["b", "c", "c"])
        let model = await pagedModel(libraryId: library(990_203), first: try page(["a", "b", "a"], hasMore: true)) { _ in next }
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])
        await model.load(reset: false)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
    }

    func testAPageOfOnlyRepeatsMovesOnToTheNextPage() async throws {
        var offsets: [String] = []
        let repeats = try page(["a", "b"], hasMore: true)
        let fresh = try page(["c"])
        let model = await pagedModel(libraryId: library(990_204), first: repeats) { offset in
            offsets.append(offset)
            return offset == "60" ? repeats : fresh
        }
        await model.load(reset: false)
        XCTAssertEqual(offsets, ["60", "120"], "Nothing new on screen would ask for the page after")
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b", "c"])
        XCTAssertFalse(model.hasMore)
    }

    func testPagingStopsWhenTheServerKeepsRepeatingTitles() async throws {
        var requests = 0
        let repeats = try page(["a", "b"], hasMore: true)
        let model = await pagedModel(libraryId: library(990_205), first: repeats) { _ in
            requests += 1
            return repeats
        }
        await model.load(reset: false)
        XCTAssertEqual(requests, 3)
        XCTAssertFalse(model.hasMore)
        XCTAssertFalse(model.loadMoreFailed)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])
    }

    func testGivenLibraryTypeSetsTheMediaType() async {
        let model = BrowseView.Model()
        await model.configure(libraryId: 8, libraryType: "mixed")
        XCTAssertEqual(model.mediaType, .mixed)
    }

    func testCachedLibraryListSetsTheMediaType() async {
        let library = Library(id: 8, name: "Mixed Media", type: "mixed", sortOrder: nil, posterUrl: nil)
        ResponseCache.shared.set(LibrariesResponse(libraries: [library]), for: CacheKey.userLibraries)
        let model = BrowseView.Model()
        await model.configure(libraryId: 8)
        XCTAssertEqual(model.mediaType, .mixed)
    }
}
