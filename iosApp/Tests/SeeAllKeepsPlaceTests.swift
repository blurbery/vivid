import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// See All reloads the pages it had after playback and other changes, and
/// only pull to refresh starts over. The pages are stubbed, two cards each.
@MainActor
final class SeeAllKeepsPlaceTests: XCTestCase {
    func testAFailedLaterPageKeepsTheGridAndTheRetryCoversIt() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 3)
        // The played card moved on, and the last page doesn't arrive.
        server.ids.removeAll { $0 == "c" }
        server.failsAt = 4
        await model.refreshLoadedPages()
        XCTAssertEqual(model.items.map(\.id), ["a", "b", "c", "d", "e", "f"])
        XCTAssertNotNil(model.error)

        server.failsAt = nil
        await model.retry()
        XCTAssertEqual(model.items.map(\.id), ["a", "b", "d", "e", "f", "g"])
        XCTAssertNil(model.error)
    }

    func testPullToRefreshStartsOverAfterAFailedReload() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 3)
        server.failsAt = 4
        await model.refreshLoadedPages()
        XCTAssertNotNil(model.error)

        // The page that fails isn't part of a pull.
        await model.refresh()
        XCTAssertEqual(model.items.map(\.id), ["a", "b"])
        XCTAssertNil(model.error)
        XCTAssertTrue(model.hasMore)
    }

    func testAnEmptiedPageFillsAgain() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 2)
        server.ids = []
        await model.refreshLoadedPages()
        XCTAssertTrue(model.items.isEmpty)
        server.ids = ["new"]
        await model.refreshLoadedPages()
        XCTAssertEqual(model.items.map(\.id), ["new"])
    }

    func testAnEmptyFirstAnswerIsAskedForAgain() async throws {
        let server = Server()
        server.ids = []
        let model = try makeModel(server, seeds: ["a", "b"])
        await model.load()
        XCTAssertEqual(model.items.map(\.id), ["a", "b"])

        // Still nothing: a row the server can't page keeps Home's cards.
        await model.refreshLoadedPages()
        XCTAssertEqual(model.items.map(\.id), ["a", "b"])
        XCTAssertFalse(model.hasMore)

        // A failure keeps them too, and the retry asks for the same page.
        server.failsAt = 0
        await model.refreshLoadedPages()
        XCTAssertNotNil(model.error)
        server.failsAt = nil
        await model.retry()
        XCTAssertEqual(model.items.map(\.id), ["a", "b"])
        XCTAssertNil(model.error)

        server.ids = ["b", "c", "d"]
        await model.refreshLoadedPages()
        XCTAssertEqual(model.items.map(\.id), ["b", "c"])
        await model.loadMore()
        XCTAssertEqual(model.items.map(\.id), ["b", "c", "d"])
        XCTAssertEqual(server.starts, [0, 0, 0, 0, 0, 2])
    }

    func testAChangeDuringAnEmptyFirstAnswerAsksAgain() async throws {
        let server = Server()
        let ids = server.ids
        server.ids = []
        let model = try makeModel(server, seeds: ["seed"])
        server.whenAsked = { _ in
            // Playback ends before the first answer, which predates it.
            if server.starts.count == 1 { await model.refreshLoadedPages() } else { server.ids = ids }
        }
        await model.load()
        XCTAssertEqual(server.starts, [0, 0])
        XCTAssertEqual(model.items.map(\.id), ["a", "b"])
        XCTAssertTrue(model.hasMore)
    }

    func testAnotherChangeDuringAReloadStillCoversEveryPage() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 3)
        let replaced = model.replacements
        server.starts = []
        server.whenAsked = { start in
            guard start == 2 else { return }
            server.whenAsked = nil
            // The first page was already read, so this reload may be too old.
            server.ids.removeFirst()
            await model.refreshLoadedPages()
            // The viewer reaches the end meanwhile.
            await model.loadMore()
        }
        await model.refreshLoadedPages()
        XCTAssertEqual(server.starts, [0, 2, 4, 0, 2, 4])
        XCTAssertEqual(model.items.map(\.id), ["b", "c", "d", "e", "f", "g"])
        XCTAssertEqual(model.replacements, replaced + 2)
        XCTAssertFalse(model.isReplacing)
    }

    func testAReplacedListSaysWhenAnotherRefreshFollows() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 2)
        let replaced = model.replacements
        var seen: [Bool] = []
        server.whenAsked = { start in
            if start == 2, model.replacements == replaced { await model.refreshLoadedPages() }
            // The second reload has begun, so the list just shown isn't final.
            if start == 0, model.replacements == replaced + 1 { seen.append(model.isReplacing) }
        }
        await model.refreshLoadedPages()
        XCTAssertEqual(seen, [true])
        XCTAssertFalse(model.isReplacing)
    }

    func testAWaitingReloadKeepsItsPagesWhenTheOneAheadIsCancelled() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 2)
        server.starts = []
        server.whenAsked = { start in
            guard start == 4 else { return }
            server.whenAsked = nil
            await model.refreshLoadedPages()
            withUnsafeCurrentTask { $0?.cancel() }
        }
        let replaced = model.replacements
        await Task { await model.loadMore() }.value
        for _ in 0..<100 where model.replacements == replaced {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(server.starts, [4, 0, 2])
        XCTAssertEqual(model.items.map(\.id), ["a", "b", "c", "d"])
    }

    func testAProfileSwitchDuringAReloadLeavesTheGridAlone() async throws {
        let server = Server()
        let model = try await loadedModel(server, pages: 3)
        server.starts = []
        server.whenAsked = { start in
            guard start == 2 else { return }
            await model.refreshLoadedPages()
            server.isCurrent = false
        }
        server.ids = ["x", "y", "z"]
        await model.refreshLoadedPages()
        XCTAssertEqual(server.starts, [0, 2])
        XCTAssertEqual(model.items.map(\.id), ["a", "b", "c", "d", "e", "f"])
        XCTAssertNil(model.error)
        XCTAssertFalse(model.isLoading)
    }

    // MARK: Fixture

    @MainActor
    private final class Server {
        var ids = ["a", "b", "c", "d", "e", "f", "g", "h"]
        var isCurrent = true
        var failsAt: Int?
        var starts: [Int] = []
        var whenAsked: (@MainActor (Int) async -> Void)?

        func page(_ start: Int) async throws -> SmartHomeQuery.Page {
            starts.append(start)
            await whenAsked?(start)
            if start == failsAt { throw URLError(.timedOut) }
            let items = try ids.dropFirst(start).prefix(2).map(SeeAllKeepsPlaceTests.item)
            return .init(items: items, hasMore: start + items.count < ids.count, snapshot: nil)
        }
    }

    private static func item(_ id: String) throws -> SectionItem {
        try JSONDecoder().decode(SectionItem.self, from: Data(#"{"contentId":"\#(id)","type":"movie","title":"Test"}"#.utf8))
    }

    private func makeModel(_ server: Server, seeds: [String] = []) throws -> HomeRowPageModel {
        let request = HomeRowPageRequest(sectionId: "row", sectionType: "continue_watching", title: "Row",
                                         seedItems: try seeds.map(Self.item))
        return HomeRowPageModel(request: request, isCurrent: { server.isCurrent }) { start, _ in
            try await server.page(start)
        }
    }

    private func loadedModel(_ server: Server, pages: Int) async throws -> HomeRowPageModel {
        let model = try makeModel(server)
        await model.load()
        for _ in 1..<pages { await model.loadMore() }
        XCTAssertEqual(model.items.count, pages * 2)
        return model
    }
}
