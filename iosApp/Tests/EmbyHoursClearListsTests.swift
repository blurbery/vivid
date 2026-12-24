import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Emby refusing an account outside its allowed hours clears an open
/// collection, playlist or filtered list and says why, as a 403 or 404 does.
/// A server that can't be reached still keeps the titles.
@MainActor
final class EmbyHoursClearListsTests: XCTestCase {
    private typealias Model = LibraryCollectionDetailView.Model
    private typealias Source = LibraryCollectionDetailView.Source

    /// What the next request gets.
    @MainActor
    private final class Server {
        var reply: Result<CatalogResponse, Error>
        init(_ reply: Result<CatalogResponse, Error>) { self.reply = reply }
        func answer() async throws -> CatalogResponse { try reply.get() }
    }

    /// Failures that don't say the account or the list was refused.
    private let notRefusals: [Error] = [
        URLError(.cannotConnectToHost), URLError(.timedOut), URLError(.notConnectedToInternet),
        URLError.unconfirmedRefusal, HTTPError.http(statusCode: 503, body: nil),
        EmbyError.invalidResponse, JellyfinError.invalidResponse,
    ]

    private func page(_ ids: [String], hasMore: Bool = false) throws -> CatalogResponse {
        let items = ids.map { #"{"content_id":"\#($0)","type":"movie","title":"\#($0)"}"# }
        let json = #"{"items":[\#(items.joined(separator: ","))],"has_more":\#(hasMore)}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CatalogResponse.self, from: Data(json.utf8))
    }

    /// A collection page showing `a b`, with more to come. Its cache entry
    /// has its own key and goes when the test ends.
    private func openPage(_ kind: LibraryCollectionKind) async throws -> (model: Model, server: Server, source: Source) {
        let source = Source(libraryId: 1, collectionId: "emby-hours-\(UUID().uuidString)", kind: kind)
        let key = CacheKey.collectionItems(source.collectionId)
        addTeardownBlock { @MainActor in ResponseCache.shared.remove(key) }
        let server = Server(.success(try page(["a", "b"], hasMore: true)))
        let model = Model(
            account: { MainTabLibraryAuthority(serverId: "server", profileId: "one") }, cachedPage: { _ in nil }
        ) { _, _, _, _ in try await server.answer() }
        await model.refresh(source)
        XCTAssertEqual(model.items.map(\.contentId), ["a", "b"])
        return (model, server, source)
    }

    private func assertShowsTheHoursMessage(_ error: ErrorState?, line: UInt = #line) {
        XCTAssertEqual(error?.message, EmbyError.accountRestricted.errorDescription, line: line)
        XCTAssertNil(error?.statusCode, "It isn't the page for a list that's missing or not allowed", line: line)
    }

    func testOutsideTheHoursARefreshClearsThePageUntilTheyStartAgain() async throws {
        for kind in [LibraryCollectionKind.regular, .playlist] {
            let (model, server, source) = try await openPage(kind)
            server.reply = .failure(EmbyError.accountRestricted)
            await model.refresh(source)
            XCTAssertTrue(model.items.isEmpty)
            assertShowsTheHoursMessage(model.error)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(ResponseCache.shared.get(CacheKey.collectionItems(source.collectionId), as: CatalogResponse.self))

            server.reply = .success(try page(["a"]))
            await model.refresh(source)
            XCTAssertEqual(model.items.map(\.contentId), ["a"], "Try Again works once the account is let in")
            XCTAssertNil(model.error)
        }
    }

    func testOutsideTheHoursALaterPageClearsThePage() async throws {
        let (model, server, _) = try await openPage(.regular)
        server.reply = .failure(EmbyError.accountRestricted)
        await model.loadMore()
        XCTAssertTrue(model.items.isEmpty)
        assertShowsTheHoursMessage(model.error)
    }

    func testAServerThatIsDownStillKeepsThePage() async throws {
        let (model, server, source) = try await openPage(.regular)
        for error in notRefusals {
            server.reply = .failure(error)
            await model.refresh(source)
            XCTAssertEqual(model.items.map(\.contentId), ["a", "b"], "\(error)")
            XCTAssertNil(model.error, "\(error)")
        }
    }

    #if os(iOS)
    func testOutsideTheHoursAFilteredListClears() async throws {
        let shown = try page(["a"]).items
        let refused = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { true }) {
            throw EmbyError.accountRestricted
        }
        XCTAssertTrue(refused.items.isEmpty)
        assertShowsTheHoursMessage(refused.error)

        for error in notRefusals {
            let kept = await SavedTitlesList.filteredTitles(shown: shown, isSameAccount: { true }) { throw error }
            XCTAssertEqual(kept.items.map(\.contentId), ["a"], "\(error)")
            XCTAssertNil(kept.error, "\(error)")
        }
    }
    #endif
}
