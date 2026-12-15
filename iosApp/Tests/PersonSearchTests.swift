import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Search's People row: Silo's `listPeople` reply, the Emby and Jellyfin
/// adapters' `/api/v1/people` route and the IDs it hands the person page.
final class PersonSearchProviderTests: XCTestCase {
    private var session: URLSession?
    private let jellyfinUser = "11111111111111111111111111111111"
    private let jellyfinPerson = "66666666666666666666666666666666"

    override func tearDown() {
        session?.invalidateAndCancel()
        session = nil
        PersonSearchRequestStub.handler = nil
        super.tearDown()
    }

    // MARK: Silo

    func testSiloPeopleReadTextIDsAndResolveRootRelativePhotos() throws {
        let data = Data("""
        {"items": [
          {"id": "7", "name": "Al Pacino", "photo_url": "/api/v2/images/people/7?sig=abc", "photo_thumbhash": "hash"},
          {"id": "8", "name": "Diane Keaton"},
          {"id": "9", "name": "Talia Shire", "photo_url": "https://cdn.example.test/talia.jpg"}
        ]}
        """.utf8)
        let people = try VividAPI.siloPeople(from: data, serverURL: "https://silo.example.test")
        XCTAssertEqual(people.map(\.id), [7, 8, 9])
        XCTAssertEqual(people.map(\.name), ["Al Pacino", "Diane Keaton", "Talia Shire"])
        XCTAssertEqual(people[0].photoUrl, "https://silo.example.test/api/v2/images/people/7?sig=abc")
        XCTAssertEqual(people[0].photoThumbhash, "hash")
        XCTAssertNil(people[1].photoUrl)
        XCTAssertEqual(people[2].photoUrl, "https://cdn.example.test/talia.jpg")
    }

    func testSiloPersonWithoutANumericIDIsLeftOutAndTheRestKept() throws {
        let data = Data("""
        {"items": [{"id": "not-a-number", "name": "Odd"}, {"name": "No ID"}, {"id": "12", "name": "Kept"}]}
        """.utf8)
        let people = try VividAPI.siloPeople(from: data, serverURL: "https://silo.example.test")
        XCTAssertEqual(people.map(\.id), [12])
    }

    func testSiloPeopleAreCappedAtTheSearchLimit() throws {
        let items = (1...30).map { #"{"id": "\#($0)", "name": "Person \#($0)"}"# }.joined(separator: ",")
        let people = try VividAPI.siloPeople(from: Data(#"{"items": [\#(items)]}"#.utf8), serverURL: "https://silo.example.test")
        XCTAssertEqual(people.count, VividAPI.peopleSearchLimit)
        XCTAssertEqual(people.first?.id, 1)
    }

    func testSiloReplyThatIsntACollectionThrows() {
        XCTAssertThrowsError(try VividAPI.siloPeople(from: Data("[]".utf8), serverURL: "https://silo.example.test"))
    }

    func testSearchResultReadsTheAdaptersNumericIDs() throws {
        let page = try JSONDecoder().decode(PersonSearchPage.self, from: Data("""
        {"items": [{"id": 42, "name": "Number", "photoUrl": "https://media.example.test/p.jpg"}]}
        """.utf8))
        XCTAssertEqual(page.items, [PersonSearchResult(id: 42, name: "Number", photoUrl: "https://media.example.test/p.jpg")])
        XCTAssertEqual(page.items[0].castMember.personId, "42")
        XCTAssertNil(page.items[0].castMember.character)
    }

    // MARK: Emby

    func testEmbyPeopleSearchQueryKeepsToTheUserAndClampsTheLimit() {
        let query = EmbyAdapter.peopleSearchQuery("tom hanks", limit: "20", userID: "user-1")
        XCTAssertEqual(query["SearchTerm"], "tom hanks")
        XCTAssertEqual(query["UserId"], "user-1")
        XCTAssertEqual(query["Limit"], "20")
        XCTAssertEqual(query["EnableImageTypes"], "Primary")
        XCTAssertEqual(EmbyAdapter.peopleSearchQuery("a", limit: nil, userID: "u")["Limit"], "20")
        XCTAssertEqual(EmbyAdapter.peopleSearchQuery("a", limit: "500", userID: "u")["Limit"], "100")
        XCTAssertEqual(EmbyAdapter.peopleSearchQuery("a", limit: "0", userID: "u")["Limit"], "1")
    }

    func testEmbyPeopleMapToThePersonShapeWithPhotos() throws {
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil
        ))
        let rows = adapter.personSearchRows([
            ["Id": "12345", "Name": "Tom Hanks", "Type": "Person", "ImageTags": ["Primary": "tag-1"]],
            ["Id": "222", "Name": "No Photo", "Type": "Person"],
            ["Id": "../333", "Name": "Unsafe ID"],
            ["Id": "444"],
            ["Name": "No ID"],
        ])
        let people = try EmbyAdapter.decode(["items": rows], as: PersonSearchPage.self).items
        XCTAssertEqual(people.map(\.id), [12345, 222])
        XCTAssertEqual(people.map(\.name), ["Tom Hanks", "No Photo"])
        let photo = try XCTUnwrap(people[0].photoUrl.flatMap { URLComponents(string: $0) })
        XCTAssertEqual(photo.host, "media.example.test")
        XCTAssertEqual(photo.path, "/emby/Items/12345/Images/Primary")
        XCTAssertEqual(photo.queryItems?.first { $0.name == "tag" }?.value, "tag-1")
        XCTAssertNil(people[1].photoUrl)
        // The person route reads Emby's own numeric ID.
        XCTAssertEqual(String(people[0].id), "12345")
    }

    func testEmbyPeopleRouteAsksPersonsWithTheSearchTerm() async throws {
        var sent: [(path: String, query: [String: String])] = []
        let adapter = EmbyAdapter(connection: EmbyConnection(
            serverURL: "https://media.example.test", token: nil, userID: "user-1", identity: nil,
            sessionOverride: stubbedSession { request in
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                sent.append((components.path, Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })))
                return (200, ["Items": [["Id": "12345", "Name": "Tom Hanks", "Type": "Person"]], "TotalRecordCount": 1])
            }
        ))
        let raw = try await adapter.route(method: "GET", path: "/api/v1/people", query: ["q": " tom ", "limit": "20"], body: nil)
        XCTAssertEqual(sent.map(\.path), ["/emby/Persons"])
        XCTAssertEqual(sent.first?.query["SearchTerm"], "tom")
        XCTAssertEqual(sent.first?.query["UserId"], "user-1")
        XCTAssertEqual(sent.first?.query["Limit"], "20")
        let page = try EmbyAdapter.decode(raw, as: PersonSearchPage.self)
        XCTAssertEqual(page.items.map(\.id), [12345])

        sent.removeAll()
        let empty = try await adapter.route(method: "GET", path: "/api/v1/people", query: ["q": "  "], body: nil)
        XCTAssertTrue(sent.isEmpty, "A blank search asks Emby for nothing")
        XCTAssertEqual(try EmbyAdapter.decode(empty, as: PersonSearchPage.self).items, [])
    }

    // MARK: Jellyfin

    func testJellyfinPeopleSearchQueryKeepsToTheUserAndClampsTheLimit() {
        let query = JellyfinAdapter.peopleSearchQuery("tom", limit: "20", userID: jellyfinUser)
        XCTAssertEqual(query["SearchTerm"], "tom")
        XCTAssertEqual(query["UserId"], jellyfinUser)
        XCTAssertEqual(query["Limit"], "20")
        XCTAssertEqual(JellyfinAdapter.peopleSearchQuery("a", limit: "500", userID: "u")["Limit"], "100")
    }

    func testJellyfinGUIDsMapToRouteIDsThatRoundTripToThePersonRoute() throws {
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: jellyfinUser, identity: nil
        ))
        let rows = adapter.personSearchRows([
            ["Id": jellyfinPerson, "Name": "Tom Hanks", "Type": "Person", "ImageTags": ["Primary": "tag-1"]],
            ["Id": "bad id", "Name": "Unsafe ID"],
            ["Id": "77777777777777777777777777777777"],
        ])
        let people = try JellyfinAdapter.decode(["items": rows], as: PersonSearchPage.self).items
        XCTAssertEqual(people.count, 1)
        let person = try XCTUnwrap(people.first)
        XCTAssertEqual(person.id, JellyfinAdapter.numberID(jellyfinPerson))
        XCTAssertEqual(person.name, "Tom Hanks")
        // The person page asks for the route ID; the adapter finds the GUID.
        XCTAssertEqual(try adapter.nativePersonID(String(person.id)), jellyfinPerson)
        let photo = try XCTUnwrap(person.photoUrl.flatMap { URLComponents(string: $0) })
        XCTAssertEqual(photo.path, "/jellyfin/Items/\(jellyfinPerson)/Images/Primary")
        XCTAssertEqual(photo.queryItems?.first { $0.name == "tag" }?.value, "tag-1")
    }

    func testJellyfinPeopleRouteAsksPersonsWithTheSearchTerm() async throws {
        var sent: [(path: String, query: [String: String])] = []
        let person = jellyfinPerson
        let adapter = JellyfinAdapter(connection: JellyfinConnection(
            serverURL: "https://media.example.test/jellyfin", token: "test-token", userID: jellyfinUser, identity: nil,
            sessionOverride: stubbedSession { request in
                let components = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
                sent.append((components.path, Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })))
                return (200, ["Items": [["Id": person, "Name": "Tom Hanks", "Type": "Person"]], "TotalRecordCount": 1])
            }
        ))
        let raw = try await adapter.route(method: "GET", path: "/api/v1/people", query: ["q": "tom", "limit": "20"], body: nil)
        XCTAssertEqual(sent.map(\.path), ["/jellyfin/Persons"])
        XCTAssertEqual(sent.first?.query["SearchTerm"], "tom")
        XCTAssertEqual(sent.first?.query["UserId"], jellyfinUser)
        let page = try JellyfinAdapter.decode(raw, as: PersonSearchPage.self)
        XCTAssertEqual(page.items.map(\.id), [JellyfinAdapter.numberID(jellyfinPerson)])
    }

    // MARK: Helpers

    private func stubbedSession(_ handler: @escaping (URLRequest) throws -> (Int, Any)) -> URLSession {
        PersonSearchRequestStub.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PersonSearchRequestStub.self]
        let session = URLSession(configuration: configuration)
        self.session = session
        return session
    }
}

/// The view model's people search beside the title search.
@MainActor
final class PersonSearchViewModelTests: XCTestCase {
    /// Queries with no pieces or hyphen splits, which nothing in a library
    /// index starts with, so only the injected requests run.
    private let firstQuery = "qzx"
    private let secondQuery = "qzv"

    override func setUp() async throws {
        try await super.setUp()
        // Other saved profiles would be searched for real; this test is
        // only about the current profile.
        let key = OtherProfileSearchSettings.storageKey
        let saved = UserDefaults.standard.object(forKey: key) as? Bool
        let wasEnabled = OtherProfileSearchSettings.shared.isEnabled
        OtherProfileSearchSettings.shared.isEnabled = false
        addTeardownBlock { @MainActor in
            OtherProfileSearchSettings.shared.isEnabled = wasEnabled
            if let saved {
                UserDefaults.standard.set(saved, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
    }

    func testPeopleAnswerForAReplacedQueryIsDropped() async throws {
        let held = HeldPeopleRequests()
        let film = try Self.page(contentID: "film")
        let model = SearchViewModel(fetchCatalog: { _ in film }, fetchPeople: { try await held.hold($0) })

        model.query = firstQuery
        await model.search(reset: true)
        model.query = secondQuery
        await model.search(reset: true)
        await waitUntil { held.requested.count == 2 }
        XCTAssertEqual(Set(held.requested), [firstQuery, secondQuery])

        held.answer(firstQuery, with: [PersonSearchResult(id: 1, name: "Stale")])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.people, [], "The replaced query's people never land")

        held.answer(secondQuery, with: [PersonSearchResult(id: 2, name: "Current")])
        await waitUntil { !model.people.isEmpty }
        XCTAssertEqual(model.people.map(\.id), [2])
        XCTAssertEqual(model.peopleQuery, secondQuery)
    }

    func testPeopleFailureLeavesTheTitlesAndClearsTheLastPeople() async throws {
        let held = HeldPeopleRequests()
        let firstPage = try Self.page(contentID: "first")
        let secondPage = try Self.page(contentID: "second")
        let model = SearchViewModel(
            fetchCatalog: { query in query["q"] == "qzx" ? firstPage : secondPage },
            fetchPeople: { try await held.hold($0) }
        )

        model.query = firstQuery
        await model.search(reset: true)
        await waitUntil { held.requested.count == 1 }
        held.answer(firstQuery, with: [PersonSearchResult(id: 1, name: "Found")])
        await waitUntil { !model.people.isEmpty }

        model.query = secondQuery
        await model.search(reset: true)
        await waitUntil { held.requested.count == 2 }
        held.fail(secondQuery, with: URLError(.notConnectedToInternet))
        await waitUntil { model.people.isEmpty }

        XCTAssertEqual(model.people, [], "The last query's people don't stay under a new query")
        XCTAssertEqual(model.results.map(\.contentId), ["second"])
        XCTAssertNil(model.error, "A people failure shows no error")
        XCTAssertTrue(model.hasSearched)
        XCTAssertFalse(model.isSearching)
    }

    func testBlankQueryClearsPeopleAndDropsTheirLateAnswer() async throws {
        let held = HeldPeopleRequests()
        let film = try Self.page(contentID: "film")
        let model = SearchViewModel(fetchCatalog: { _ in film }, fetchPeople: { try await held.hold($0) })

        model.query = firstQuery
        await model.search(reset: true)
        await waitUntil { held.requested.count == 1 }
        held.answer(firstQuery, with: [PersonSearchResult(id: 1, name: "Found")])
        await waitUntil { !model.people.isEmpty }

        model.query = secondQuery
        await model.search(reset: true)
        await waitUntil { held.requested.count == 2 }
        model.query = ""
        model.queryDidChange()
        XCTAssertEqual(model.people, [])
        XCTAssertEqual(model.peopleQuery, "")

        held.answer(secondQuery, with: [PersonSearchResult(id: 2, name: "Late")])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(model.people, [], "An answer after the field was cleared never lands")
        XCTAssertEqual(model.results.map(\.contentId), [])
    }

    // MARK: Helpers

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func page(contentID: String) throws -> CatalogResponse {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(CatalogResponse.self, from: Data("""
        {"items": [{"content_id": "\(contentID)", "type": "movie", "title": "Qzx Film"}], "has_more": false}
        """.utf8))
    }
}

/// People requests that stay open until the test answers them.
@MainActor
private final class HeldPeopleRequests {
    private(set) var requested: [String] = []
    private var waiting: [String: CheckedContinuation<[PersonSearchResult], Error>] = [:]

    func hold(_ query: String) async throws -> [PersonSearchResult] {
        try await withCheckedThrowingContinuation { continuation in
            requested.append(query)
            waiting[query] = continuation
        }
    }

    func answer(_ query: String, with people: [PersonSearchResult]) {
        waiting.removeValue(forKey: query)?.resume(returning: people)
    }

    func fail(_ query: String, with error: Error) {
        waiting.removeValue(forKey: query)?.resume(throwing: error)
    }
}

private final class PersonSearchRequestStub: URLProtocol {
    // Read and written only while `lock` is held. Not a `Mutex`, because the
    // handler is a test's closure returning `Any`, which isn't Sendable.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedHandler: ((URLRequest) throws -> (Int, Any))?
    static var handler: ((URLRequest) throws -> (Int, Any))? {
        get { lock.lock(); defer { lock.unlock() }; return storedHandler }
        set { lock.lock(); defer { lock.unlock() }; storedHandler = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // A request still in flight after its test's tearDown cleared the
        // handler fails on its own instead of asserting into the next test.
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
            return
        }
        do {
            let (status, body) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: body, options: .fragmentsAllowed))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
