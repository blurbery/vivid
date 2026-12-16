import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Telling Silo, Emby and Jellyfin apart when the address answers as another
/// type than the one picked.
final class ServerTypeDetectionTests: XCTestCase {
    private var testSession: URLSession?

    override func tearDown() {
        testSession?.invalidateAndCancel()
        testSession = nil
        ServerTypeStub.reply = nil
        super.tearDown()
    }

    // MARK: Classifying /System/Info/Public

    func testJellyfinNamesItself() {
        let info: [String: Any] = ["Id": "abc", "Version": "10.10.3", "ProductName": "Jellyfin Server", "ServerName": "Home"]
        XCTAssertEqual(ServerProduct.provider(forPublicInfo: info), .jellyfin)
    }

    func testEmbyIsKnownByItsVersionWithoutAProductName() {
        XCTAssertEqual(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "4.9.1.80"]), .emby)
        XCTAssertEqual(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "3.5.2.0"]), .emby)
    }

    func testAProductNameWinsOverTheVersion() {
        XCTAssertEqual(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "4.9.1.80", "ProductName": "Jellyfin Server"]), .jellyfin)
        XCTAssertEqual(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "12.0.0.0", "ProductName": "Emby Server"]), .emby)
    }

    func testAnAmbiguousReplySaysNothing() {
        // Version 10 or later with no product name: an early Jellyfin or a
        // future Emby, so neither probe may reject it.
        XCTAssertNil(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "10.2.0"]))
        XCTAssertNil(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "beta"]))
        XCTAssertNil(ServerProduct.provider(forPublicInfo: ["Id": "abc", "Version": "0.9"]))
    }

    func testAReplyThatIsntAServerSaysNothing() {
        XCTAssertNil(ServerProduct.provider(forPublicInfo: ["Version": "4.9.1.80"]), "No Id")
        XCTAssertNil(ServerProduct.provider(forPublicInfo: ["Id": "abc"]), "No Version")
        XCTAssertNil(ServerProduct.provider(forPublicInfo: ["Id": 1, "Version": "4.9.1.80"]), "Id isn't a string")
        XCTAssertNil(ServerProduct.provider(forPublicInfo: [:]))
    }

    func testOtherTypesNeverRepeatTheChosenOne() {
        for chosen in [MediaServerProvider.silo, .emby, .jellyfin] {
            let others = ServerProduct.otherTypes(than: chosen)
            XCTAssertFalse(others.contains(chosen))
            XCTAssertEqual(Set(others).count, 2)
        }
        // Emby and Jellyfin are the likeliest mix-up, so each is asked first.
        XCTAssertEqual(ServerProduct.otherTypes(than: .emby).first, .jellyfin)
        XCTAssertEqual(ServerProduct.otherTypes(than: .jellyfin).first, .emby)
    }

    // MARK: Probes

    func testTheJellyfinProbeOffersEmbyForAnEmbyServer() async {
        let session = stubbed { path in
            XCTAssertEqual(path, "/System/Info/Public")
            return (200, ["Id": "emby-id", "Version": "4.9.1.80", "ServerName": "Home"])
        }
        do {
            _ = try await JellyfinConnection.probe(serverURL: "https://media.example.test", session: session)
            XCTFail("An Emby server must not be found as Jellyfin")
        } catch {
            XCTAssertEqual(error as? ServerTypeMismatch, ServerTypeMismatch(detected: .emby))
        }
    }

    func testTheEmbyProbeOffersJellyfinForAJellyfinServer() async {
        let session = stubbed { path in
            XCTAssertEqual(path, "/emby/System/Info/Public")
            return (200, ["Id": "jf-id", "Version": "10.8.13", "ProductName": "Jellyfin Server"])
        }
        do {
            _ = try await EmbyConnection.probe(serverURL: "https://media.example.test", session: session)
            XCTFail("A Jellyfin server must not be found as Emby")
        } catch {
            XCTAssertEqual(error as? ServerTypeMismatch, ServerTypeMismatch(detected: .jellyfin))
        }
    }

    func testEachProbeStillFindsItsOwnServer() async throws {
        let jellyfin = stubbed { _ in (200, ["Id": "jf-id", "Version": "10.10.3", "ProductName": "Jellyfin Server", "ServerName": "JF"]) }
        let jellyfinName = try await JellyfinConnection.probe(serverURL: "https://media.example.test/jellyfin", session: jellyfin)
        XCTAssertEqual(jellyfinName, "JF")

        let emby = stubbed { _ in (200, ["Id": "emby-id", "Version": "4.9.1.80", "ServerName": "Emby Home"]) }
        let embyName = try await EmbyConnection.probe(serverURL: "https://media.example.test", session: emby)
        XCTAssertEqual(embyName, "Emby Home")
    }

    func testAnAmbiguousReplyIsAcceptedByEitherProbe() async throws {
        // No product name and version 10 or later: kept as before, never
        // turned into an offer to switch.
        let ambiguous = stubbed { _ in (200, ["Id": "x", "Version": "10.2.0", "ServerName": "Old"]) }
        let asJellyfin = try await JellyfinConnection.probe(serverURL: "https://media.example.test", session: ambiguous)
        XCTAssertEqual(asJellyfin, "Old")
        let asEmby = try await EmbyConnection.probe(serverURL: "https://media.example.test", session: ambiguous)
        XCTAssertEqual(asEmby, "Old")
    }

    // MARK: Asking an address what it is

    func testAFailedEmbyPickFindsJellyfinAtTheUnprefixedPath() async {
        let session = stubbed { path in
            path == "/System/Info/Public"
                ? (200, ["Id": "jf", "Version": "10.10.3", "ProductName": "Jellyfin Server"])
                : (404, [:])
        }
        let found = await ServerAddressProbe.identify("https://media.example.test", order: ServerProduct.otherTypes(than: .emby),
                                                      session: session)
        XCTAssertEqual(found, .jellyfin)
        XCTAssertEqual(ServerTypeStub.paths, ["/System/Info/Public"], "Stops at the first type that claims it")
    }

    func testAFailedJellyfinPickFindsEmbyUnderItsPrefix() async {
        let session = stubbed { path in
            path == "/emby/System/Info/Public" ? (200, ["Id": "emby", "Version": "4.9.1.80"]) : (404, [:])
        }
        let found = await ServerAddressProbe.identify("https://media.example.test", order: ServerProduct.otherTypes(than: .jellyfin),
                                                      session: session)
        XCTAssertEqual(found, .emby)
    }

    func testAFailedPickFindsSiloByItsIdentityThenHealth() async {
        let identity = stubbed { path in
            path == "/api/v2/system/identity" ? (200, ["server_id": "silo-1"]) : (404, [:])
        }
        let byIdentity = await ServerAddressProbe.identify("https://media.example.test", order: ServerProduct.otherTypes(than: .jellyfin),
                                                           session: identity)
        XCTAssertEqual(byIdentity, .silo)

        let health = stubbed { path in
            path == "/api/v1/health" ? (200, ["status": "ok"]) : (404, [:])
        }
        let byHealth = await ServerAddressProbe.identify("https://media.example.test", order: [.silo], session: health)
        XCTAssertEqual(byHealth, .silo)
    }

    func testNothingAnsweringStopsAtTheFirstRequest() async {
        // A dead host is asked once, not once per type.
        for order in [[MediaServerProvider.silo, .jellyfin, .emby], [.jellyfin, .emby, .silo]] {
            let session = stubbed { _ in nil }
            let found = await ServerAddressProbe.identify("https://media.example.test", order: order, session: session)
            XCTAssertNil(found)
            XCTAssertEqual(ServerTypeStub.paths.count, 1, "\(order)")
        }
    }

    func testAnAddressEndingInEmbyIsAskedOnce() async {
        let session = stubbed { _ in (404, [:]) }
        let found = await ServerAddressProbe.identify("https://media.example.test/emby", order: [.jellyfin, .emby], session: session)
        XCTAssertNil(found)
        XCTAssertEqual(ServerTypeStub.paths, ["/emby/System/Info/Public"])
    }

    func testAnAmbiguousReplyCountsOnlyForThePickedTypesOwnPath() async {
        let reply: (String) -> (Int, [String: Any])? = { path in
            path == "/System/Info/Public" ? (200, ["Id": "old", "Version": "10.2.0"]) : (404, [:])
        }
        let picked = await ServerAddressProbe.identify("https://media.example.test", order: [.jellyfin, .emby, .silo], picked: .jellyfin,
                                                       session: stubbed(reply))
        XCTAssertEqual(picked, .jellyfin, "The Jellyfin check accepts it, so detection must not offer another type")
        let unpicked = await ServerAddressProbe.identify("https://media.example.test", order: [.jellyfin, .silo],
                                                         session: stubbed(reply))
        XCTAssertNil(unpicked, "Not claimed by any type")
    }

    func testAnAmbiguousReplyUnderTheEmbyPrefixIsntOfferedAsEmby() async {
        // An early Jellyfin answering Emby's prefix with no product name.
        let reply: (String) -> (Int, [String: Any])? = { path in
            path == "/emby/System/Info/Public" ? (200, ["Id": "old", "Version": "10.1.0"]) : (404, [:])
        }
        let unpicked = await ServerAddressProbe.identify("https://media.example.test", order: ServerProduct.otherTypes(than: .silo),
                                                         session: stubbed(reply))
        XCTAssertNil(unpicked, "Only clear evidence offers another type")
        let picked = await ServerAddressProbe.identify("https://media.example.test", order: [.emby, .jellyfin, .silo], picked: .emby,
                                                       session: stubbed(reply))
        XCTAssertEqual(picked, .emby, "The Emby check accepts it, so detection must not offer another type")
    }

    // MARK: Which failures heard from the host

    func testOnlyFailuresThatHeardFromTheHostAreAskedWhatTheyAre() {
        XCTAssertFalse(ServerAddressForm.hostAnswered(URLError(.cannotConnectToHost)))
        XCTAssertFalse(ServerAddressForm.hostAnswered(URLError(.timedOut)))
        XCTAssertFalse(ServerAddressForm.hostAnswered(URLError(.notConnectedToInternet)))
        XCTAssertFalse(ServerAddressForm.hostAnswered(HTTPError.network(underlying: URLError(.cannotFindHost))))
        XCTAssertFalse(ServerAddressForm.hostAnswered(HTTPError.http(statusCode: 502, body: nil)), "A proxy whose server is down")
        XCTAssertFalse(ServerAddressForm.hostAnswered(CancellationError()))
        XCTAssertTrue(ServerAddressForm.hostAnswered(HTTPError.http(statusCode: 404, body: nil)))
        XCTAssertTrue(ServerAddressForm.hostAnswered(HTTPError.invalidResponse))
        XCTAssertTrue(ServerAddressForm.hostAnswered(EmbyError.invalidResponse))
        XCTAssertTrue(ServerAddressForm.hostAnswered(JellyfinError.invalidResponse))
    }

    // MARK: Wording

    func testTheOfferNamesBothTypes() {
        XCTAssertEqual(ServerTypeMismatch.title(for: .emby), "This is an Emby server.")
        XCTAssertEqual(ServerTypeMismatch.title(for: .jellyfin), "This is a Jellyfin server.")
        XCTAssertEqual(ServerTypeMismatch.title(for: .silo), "This is a Silo server.")
        XCTAssertEqual(ServerTypeMismatch.detail(chosen: .jellyfin), "It answered at this address, but not as Jellyfin.")
        XCTAssertEqual(ServerTypeMismatch.continueTitle(for: .emby), "Continue with Emby")
        XCTAssertEqual(ServerTypeMismatch(detected: .emby).localizedDescription, "This is an Emby server.")
    }

    // MARK: Helpers

    /// `reply` gives the status and JSON body for a path, or nil for no
    /// connection at all.
    private func stubbed(_ reply: @escaping (String) -> (Int, [String: Any])?) -> URLSession {
        ServerTypeStub.paths = []
        ServerTypeStub.reply = { request in reply(request.url?.path ?? "") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ServerTypeStub.self]
        let session = URLSession(configuration: configuration)
        testSession?.invalidateAndCancel()
        testSession = session
        return session
    }
}

private final class ServerTypeStub: URLProtocol {
    // Read and written only while `lock` is held.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedReply: ((URLRequest) -> (Int, [String: Any])?)?
    nonisolated(unsafe) private static var storedPaths: [String] = []
    static var reply: ((URLRequest) -> (Int, [String: Any])?)? {
        get { lock.lock(); defer { lock.unlock() }; return storedReply }
        set { lock.lock(); defer { lock.unlock() }; storedReply = newValue }
    }
    /// Every path asked, in order.
    static var paths: [String] {
        get { lock.lock(); defer { lock.unlock() }; return storedPaths }
        set { lock.lock(); defer { lock.unlock() }; storedPaths = newValue }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let reply = Self.reply, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        Self.lock.lock(); Self.storedPaths.append(url.path); Self.lock.unlock()
        guard let (status, body) = reply(request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
