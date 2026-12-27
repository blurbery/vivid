import SwiftUI
import XCTest
@testable import Vivid

/// A shared movie or series: what the link says, how the title is found on
/// another server, and how the link opens.
@MainActor
final class SharedTitleLinkTests: XCTestCase {
    // MARK: The link

    func testALinkNamesOnlyAPublicID() throws {
        let link = try XCTUnwrap(SharedTitleLink(detail: detail(type: "movie", tmdb: "603", imdb: "tt0133093")))
        XCTAssertEqual(link.webURL.absoluteString, "https://vividapp.co/title/movie/tmdb-603")
        XCTAssertEqual(link.appURL.absoluteString, "vivid://title/movie/tmdb-603")
        let imdbOnly = try XCTUnwrap(SharedTitleLink(detail: detail(type: "series", imdb: "tt0903747")))
        XCTAssertEqual(imdbOnly.webURL.absoluteString, "https://vividapp.co/title/series/imdb-tt0903747")
        for link in [link, imdbOnly] {
            XCTAssertEqual(SharedTitleLink(url: link.webURL), link)
            XCTAssertEqual(SharedTitleLink(url: link.appURL), link)
        }
    }

    func testOnlyMoviesAndSeriesWithAPublicIDAreShared() throws {
        XCTAssertNil(SharedTitleLink(detail: try detail(type: "movie")))
        XCTAssertNil(SharedTitleLink(detail: try detail(type: "movie", tmdb: "0", imdb: "nm0000206")))
        XCTAssertNil(SharedTitleLink(detail: try detail(type: "episode", tmdb: "62085")))
        // The website and the relay take ten digits.
        XCTAssertEqual(SharedTitleLink(detail: try detail(type: "movie", tmdb: "12345678901", imdb: "tt0133093"))?.id, .imdb("tt0133093"))
        XCTAssertNil(SharedTitleLink(detail: try detail(type: "season", tmdb: "3572")))
    }

    func testAnythingElseIsNotASharedTitle() throws {
        for link in [
            "https://vividapp.co/privacy", "https://vividapp.co/title/movie", "http://vividapp.co/title/movie/tmdb-603",
            "https://example.com/title/movie/tmdb-603", "https://vividapp.co.example.com/title/movie/tmdb-603",
            "https://vividapp.co/title/movie/tmdb-603/extra", "https://vividapp.co/title/person/tmdb-603",
            "https://vividapp.co/title/movie/tmdb--603", "https://vividapp.co/title/movie/imdb-603",
            "https://vividapp.co/title/movie/imdb-tt0133093%2F..", "vivid://item/movie", "vivid://title/movie/603",
        ] {
            XCTAssertNil(SharedTitleLink(url: try XCTUnwrap(URL(string: link))), link)
        }
    }

    // MARK: Finding it

    func testTheSavedIndexAnswersWithoutTMDb() async {
        let library = Library(indexed: [candidate("here", .movie, tmdb: "603")])
        let resolver = SharedTitleResolver(
            library: library, facts: { _ in XCTFail("TMDb isn't needed"); return nil }, canRequest: { true })
        let answer = await resolver.resolve(.init(kind: .movie, id: .tmdb(603)))
        XCTAssertEqual(answer, .item("here"))
        XCTAssertEqual(library.searches, [])
    }

    func testANameFromTMDbFindsATitleTheIndexLacks() async {
        // The server names it in its own language, so the first name misses.
        let library = Library(named: ["La casa de papel": [
            candidate("remake", .series, title: "La casa de papel", tmdb: "1"),
            candidate("found", .series, title: "La casa de papel", tmdb: "71446"),
        ]])
        let answer = await resolver(library, names: ["Money Heist", "La casa de papel"], id: 71446)
            .resolve(.init(kind: .series, id: .tmdb(71446)))
        XCTAssertEqual(answer, .item("found"))
        XCTAssertEqual(library.searches, ["Money Heist", "La casa de papel"])
    }

    /// The first name can find an unrelated title that holds no IDs.
    func testAnExactIDUnderALaterNameBeatsANameAlone() async {
        let library = Library(named: [
            "Haus": [candidate("unrelated", .movie, title: "Haus", tmdb: nil)],
            "House": [candidate("exact", .movie, title: "House", tmdb: "603")],
        ])
        let link = SharedTitleLink(kind: .movie, id: .tmdb(603))
        let exact = await resolver(library, names: ["Haus", "House"], id: 603).resolve(link)
        XCTAssertEqual(exact, .item("exact"))
        let nameOnly = await resolver(library, names: ["Haus"], id: 603).resolve(link)
        XCTAssertEqual(nameOnly, .item("unrelated"))
    }

    /// The same name on a title that says it's a different one.
    func testAnotherTitleWithTheNameIsNotOpened() async {
        let library = Library(named: ["The Matrix": [candidate("wrong", .movie, title: "The Matrix", tmdb: "9")]])
        let link = SharedTitleLink(kind: .movie, id: .tmdb(603))
        let requests = await resolver(library, names: ["The Matrix"], id: 603, canRequest: true).resolve(link)
        XCTAssertEqual(requests, .request(.movie, 603))
        let none = await resolver(library, names: ["The Matrix"], id: 603).resolve(link)
        XCTAssertEqual(none, .notInLibrary("The Matrix"))
    }

    /// TMDb's names and year fit both shows, and only their TVDb IDs differ.
    func testATVDbIDTellsTwoShowsApart() async {
        func show(_ id: String, tvdb: String) -> PrismCandidate {
            PrismCandidate(itemID: id, kind: .series, title: "Utopia", year: 2014, tvdbId: tvdb)
        }
        let facts = SharedTitleResolver.Facts(tmdbID: 46511, tvdbID: "264991", names: ["Utopia"], year: 2013)
        let link = SharedTitleLink(kind: .series, id: .tmdb(46511))
        for (library, expected) in [
            (Library(named: ["Utopia": [show("other", tvdb: "281593")]]), SharedTitleAnswer.notInLibrary("Utopia")),
            (Library(named: ["Utopia": [show("other", tvdb: "281593"), show("right", tvdb: "264991")]]), .item("right")),
        ] {
            let answer = await SharedTitleResolver(library: library, facts: { _ in facts }, canRequest: { false }).resolve(link)
            XCTAssertEqual(answer, expected)
        }
    }

    func testASlowLookupGivesUp() async {
        let resolver = SharedTitleResolver(
            library: Library(), facts: { _ in await Task.detached { try? await Task.sleep(for: .seconds(5)) }.value; return nil }, canRequest: { true })
        let started = ContinuousClock.now
        let answer = await resolver.resolve(.init(kind: .movie, id: .tmdb(603)), within: .milliseconds(50))
        XCTAssertEqual(answer, .failed)
        XCTAssertLessThan(started.duration(to: .now), .seconds(3), "it doesn't wait for a read that ignores the cancel")
    }

    func testAnIMDbLinkUsesTheIndexOnceTMDbKnowsIt() async {
        let library = Library(indexed: [candidate("here", .movie, tmdb: "603")])
        let answer = await resolver(library, names: ["The Matrix"], id: 603)
            .resolve(.init(kind: .movie, id: .imdb("tt0133093")))
        XCTAssertEqual(answer, .item("here"))
        XCTAssertEqual(library.searches, [])
    }

    func testAFailureIsNotAMissingTitle() async {
        let link = SharedTitleLink(kind: .movie, id: .tmdb(603))
        let server = await resolver(Library(fails: true), names: ["The Matrix"], id: 603).resolve(link)
        XCTAssertEqual(server, .failed)
        let tmdb = await SharedTitleResolver(
            library: Library(), facts: { _ in throw URLError(.timedOut) }, canRequest: { true }).resolve(link)
        XCTAssertEqual(tmdb, .failed)
        let unknown = await SharedTitleResolver(
            library: Library(), facts: { _ in nil }, canRequest: { true }).resolve(link)
        XCTAssertEqual(unknown, .notInLibrary(nil))
    }

    // MARK: Opening it

    func testAWebLinkOpensTheTitlesPageAndPlaysNothing() async throws {
        let model = makeModel { _ in .item("here") }
        model.handleDeepLink(web)
        await model.sharedTitleTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "here")
        XCTAssertNil(model.router.presentedPlayer)
        XCTAssertNil(model.pendingDeepLink)
    }

    /// iOS can deliver one tap twice.
    func testATapDeliveredTwiceOpensOnePage() async throws {
        let model = makeModel { _ in await Task.yield(); return .item("here") }
        model.handleDeepLink(web)
        let first = model.sharedTitleTap
        model.handleDeepLink(web)
        await first?.value
        await model.sharedTitleTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "here")
        // Also when the second comes after the first has opened.
        model.handleDeepLink(web)
        await model.sharedTitleTap?.value
        XCTAssertTrue(model.router.itemDetailPath.isEmpty)
    }

    func testItWaitsForSignInAndOpensForWhoeverIsChosen() async throws {
        let model = makeModel { _ in .item("here") }
        model.router.authState = .needsLogin
        model.handleDeepLink(web)
        XCTAssertNil(model.sharedTitleTap)
        model.router.authState = .authenticated

        model.selectingAccount = { true }
        model.openPendingDeepLink()
        XCTAssertNotNil(model.pendingDeepLink)
        XCTAssertNil(model.router.presentedItemDetail)

        model.selectingAccount = { false }
        model.selectedAccount = { "other" }
        model.openPendingDeepLink()
        await model.sharedTitleTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "here")
    }

    func testItWaitsForAnOpenVideo() async throws {
        let model = makeModel { _ in .item("here") }
        model.router.presentPlayer(contentId: "playing")
        model.handleDeepLink(web)
        XCTAssertNil(model.sharedTitleTap)
        XCTAssertNotNil(model.pendingDeepLink)
        model.router.presentedPlayer = nil
        model.selectedAccount = { "other" }
        model.openPendingDeepLink()
        await model.sharedTitleTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "here")
    }

    func testAVideoOrALockDuringTheLookupKeepsItWaiting() async throws {
        for locks in [true, false] {
            let model = makeModel { _ in .failed }
            model.resolveSharedTitle = { [weak model] _ in
                if locks { model?.selectingAccount = { true } } else { model?.router.presentPlayer(contentId: "playing") }
                return .item("here")
            }
            model.handleDeepLink(web)
            await model.sharedTitleTap?.value
            XCTAssertNil(model.router.presentedItemDetail)
            XCTAssertNotNil(model.pendingDeepLink)

            model.resolveSharedTitle = { _ in .item("here") }
            model.selectingAccount = { false }
            model.router.presentedPlayer = nil
            model.openPendingDeepLink()
            await model.sharedTitleTap?.value
            XCTAssertEqual(model.router.presentedItemDetail?.contentId, "here")
        }
    }

    /// A notification tapped during the lookup is what opens.
    func testAnAlertTakesOverFromTheLookup() async throws {
        let model = makeModel { _ in await Task.yield(); return .item("shared") }
        model.resolveAvailability = { _ in .item("alert") }
        model.handleDeepLink(web)
        let lookup = model.sharedTitleTap
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://availability/token")))
        await lookup?.value
        await model.availabilityTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "alert")
        XCTAssertTrue(model.router.itemDetailPath.isEmpty)
    }

    func testAnAnswerForAnotherProfileIsAskedForAgain() async throws {
        let model = makeModel { _ in .failed }
        model.resolveSharedTitle = { [weak model] _ in
            guard model?.selectedAccount() == "owner" else { return .item("theirs") }
            model?.selectedAccount = { "other" }
            return .item("owners")
        }
        model.handleDeepLink(web)
        await model.sharedTitleTap?.value
        await model.sharedTitleTap?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "theirs")
    }

    func testANewerLinkTakesOver() async throws {
        let model = makeModel { _ in await Task.yield(); return .item("shared") }
        model.handleDeepLink(web)
        let lookup = model.sharedTitleTap
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/next")))
        await lookup?.value
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "next")
        XCTAssertNil(model.pendingDeepLink)
    }

    func testATitleThatIsNotHere() async throws {
        let requests = makeModel { _ in .request(.movie, 603) }
        requests.handleDeepLink(web)
        await requests.sharedTitleTap?.value
        XCTAssertEqual(requests.router.requestedPage, .requestDetail(mediaType: .movie, tmdbId: 603))

        for (answer, problem) in [(SharedTitleAnswer.notInLibrary("The Matrix"), SharedTitleProblem.notInLibrary("The Matrix")),
                                  (.failed, .failed)] {
            let model = makeModel { _ in answer }
            var shown: [SharedTitleProblem] = []
            model.showSharedTitleProblem = { problem, _ in shown.append(problem) }
            model.handleDeepLink(web)
            await model.sharedTitleTap?.value
            XCTAssertEqual(shown, [problem])
            XCTAssertNil(model.router.presentedItemDetail)
            XCTAssertNil(model.pendingDeepLink)
        }
    }

    // MARK: Fixture

    private let web = URL(string: "https://vividapp.co/title/movie/tmdb-603")!

    private func makeModel(_ answer: @escaping @MainActor (SharedTitleLink) async -> SharedTitleAnswer) -> AppRootModel {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        model.openPlayer = OpenPlayer(accounts: { TVSavedAccountStore.shared })
        model.resolveSharedTitle = answer
        model.showSharedTitleProblem = { _, _ in }
        return model
    }

    private func resolver(_ library: Library, names: [String], id: Int, canRequest: Bool = false) -> SharedTitleResolver {
        SharedTitleResolver(
            library: library,
            facts: { _ in .init(tmdbID: id, imdbID: nil, names: names, year: nil) },
            canRequest: { canRequest }
        )
    }

    private func detail(type: String, tmdb: String? = nil, imdb: String? = nil) throws -> ItemDetail {
        var fields: [String: Any] = ["contentId": "server-item", "type": type, "title": "The Matrix"]
        fields["tmdbId"] = tmdb
        fields["imdbId"] = imdb
        return try JSONDecoder().decode(ItemDetail.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func candidate(_ id: String, _ kind: PrismCandidate.Kind, title: String = "The Matrix", tmdb: String?) -> PrismCandidate {
        PrismCandidate(itemID: id, kind: kind, title: title, tmdbId: tmdb)
    }

    private final class Library: PrismLibraryLookup, @unchecked Sendable {
        let indexed: [PrismCandidate]
        let named: [String: [PrismCandidate]]
        let fails: Bool
        private(set) var searches: [String] = []

        init(indexed: [PrismCandidate] = [], named: [String: [PrismCandidate]] = [:], fails: Bool = false) {
            self.indexed = indexed
            self.named = named
            self.fails = fails
        }

        func titles(kind: PrismCandidate.Kind, providerID: PrismProviderID) async throws -> [PrismCandidate] { indexed }

        func titles(kind: PrismCandidate.Kind, named name: String) async throws -> [PrismCandidate] {
            if fails { throw URLError(.cannotConnectToHost) }
            searches.append(name)
            return named[name] ?? []
        }

        func episode(seriesItemID: String, season: Int, episode: Int) async throws -> PrismCandidate? { nil }
        func versions(of item: PrismCandidate) async throws -> [PrismVersion] { [] }
    }
}
