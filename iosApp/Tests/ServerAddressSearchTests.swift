import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Finding the server behind what was typed: a silent address no longer
/// holds up the others, HTTPS still wins over a faster plain HTTP reply, and
/// only the address chosen is saved. The checks are Jellyfin's real ones on
/// a stubbed transport, and every pause ends when the test says so.
@MainActor
final class ServerAddressSearchTests: XCTestCase {
    private static let https = "https://192.168.1.20"
    private static let http = "http://192.168.1.20"
    private static let usual = "http://192.168.1.20:8096"
    private static let all = [https, http, usual]

    private var session: URLSession!
    private var pauses: HeldPauses!
    private var saved: [String] = []

    override func setUp() async throws {
        AddressStub.reset()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AddressStub.self]
        configuration.timeoutIntervalForRequest = 10
        session = URLSession(configuration: configuration)
        pauses = HeldPauses()
        saved = []
    }

    override func tearDown() async throws {
        session.invalidateAndCancel()
        session = nil
        pauses = nil
        AddressStub.reset()
    }

    // MARK: Silent, refused and untrusted addresses

    func testASilentPortDoesntHoldUpTheOneThatWorks() async {
        AddressStub.set(Self.usual, .server)
        let search = connect(makeForm())
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests([Self.https, Self.http])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests(Self.all)
        await waitForPause(ServerAddressSearch.grace)
        XCTAssertEqual(saved, [], "The earlier addresses still have their chance")
        await endPause(ServerAddressSearch.grace)

        let status = await search.value
        XCTAssertNotNil(status)
        XCTAssertEqual(saved, [Self.usual])
        await waitForStopped([Self.https, Self.http])
    }

    func testRefusedAddressesAreFollowedAtOnce() async {
        AddressStub.set(Self.https, .fails(.cannotConnectToHost))
        AddressStub.set(Self.http, .fails(.cannotConnectToHost))
        AddressStub.set(Self.usual, .server)
        // No pause is ended, so an answer here waited for none.
        let status = await connect(makeForm()).value
        XCTAssertNotNil(status)
        XCTAssertEqual(AddressStub.requested, Self.all)
        XCTAssertEqual(saved, [Self.usual])
    }

    func testARefusalAfterASilentPortStartsTheNextAtOnce() async {
        AddressStub.set(Self.http, .fails(.cannotConnectToHost))
        AddressStub.set(Self.usual, .server)
        let search = connect(makeForm())
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests(Self.all)
        await waitForPause(ServerAddressSearch.grace)
        await endPause(ServerAddressSearch.grace)
        _ = await search.value
        XCTAssertEqual(saved, [Self.usual])
    }

    func testACertificateErrorGoesOnToPlainHTTPAsBefore() async {
        AddressStub.set(Self.https, .fails(.serverCertificateUntrusted))
        AddressStub.set(Self.http, .server)
        let status = await connect(makeForm()).value
        XCTAssertNotNil(status)
        XCTAssertEqual(AddressStub.requested, [Self.https, Self.http], "Nothing is asked after the one that answered")
        XCTAssertEqual(saved, [Self.http])
    }

    // MARK: HTTPS first

    func testHTTPSThatAnswersFirstAsksNothingElse() async {
        AddressStub.set(Self.https, .server)
        _ = await connect(makeForm()).value
        XCTAssertEqual(AddressStub.requested, [Self.https])
        XCTAssertEqual(saved, [Self.https])
    }

    func testSlowHTTPSBeatsAFasterPlainHTTPReply() async {
        AddressStub.set(Self.http, .server)
        let search = connect(makeForm())
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        // Plain HTTP has answered once the grace starts.
        await waitForPause(ServerAddressSearch.grace)
        XCTAssertEqual(saved, [], "Plain HTTP isn't chosen for replying first")
        AddressStub.answer(Self.https, .server)

        _ = await search.value
        XCTAssertEqual(saved, [Self.https], "Only the winner is saved")
        XCTAssertEqual(AddressStub.requested, [Self.https, Self.http], "Nothing is asked after an answer")
    }

    func testPlainHTTPWinsAsSoonAsSlowHTTPSFails() async {
        AddressStub.set(Self.http, .server)
        let search = connect(makeForm())
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForPause(ServerAddressSearch.grace)
        AddressStub.answer(Self.https, .fails(.serverCertificateUntrusted))
        _ = await search.value
        XCTAssertEqual(saved, [Self.http])
    }

    func testAPublicHostIsOnlyEverAskedOverHTTPS() async throws {
        let candidates = try ServerAddressForm.candidates(
            typed: "media.example.test", portField: "", choice: .auto, provider: .jellyfin, spelling: { $0 }
        ).get()
        let search = connect(makeForm(), candidates)
        await waitForRequests(["https://media.example.test"])
        XCTAssertEqual(pauses.count(ServerAddressSearch.headStart), 0, "There's no next address to start")
        AddressStub.answer("https://media.example.test", .fails(.timedOut))
        let status = await search.value
        XCTAssertNil(status)
        XCTAssertEqual(AddressStub.requested, ["https://media.example.test"])
    }

    // MARK: Nothing answering

    func testNothingAnsweringSavesNothingAndKeepsItsMessage() async {
        let form = makeForm()
        let search = connect(form)
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests([Self.https, Self.http])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests(Self.all)
        // They give up in another order than they were asked.
        for address in [Self.usual, Self.https, Self.http] { AddressStub.answer(address, .fails(.timedOut)) }

        let status = await search.value
        XCTAssertNil(status)
        XCTAssertEqual(form.message, String(localized: "Could not reach a \(MediaServerProvider.jellyfin.name) server at that address."))
        XCTAssertNil(form.detectedServer)
        XCTAssertEqual(saved, [])
        XCTAssertEqual(AddressStub.requested, Self.all)
    }

    func testTheFirstOtherTypeInOrderIsStillTheOneOffered() async {
        let form = makeForm()
        let search = connect(form)
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests([Self.https, Self.http])
        AddressStub.answer(Self.http, .otherType)
        await waitForRequests(Self.all)
        AddressStub.answer(Self.usual, .fails(.cannotConnectToHost))
        AddressStub.answer(Self.https, .otherType)
        _ = await search.value
        XCTAssertEqual(form.detectedServer, ServerAddressForm.DetectedServer(provider: .emby, address: Self.https))
        XCTAssertNil(form.message)
        XCTAssertEqual(saved, [])
    }

    func testAServerThatCouldntBeSavedShowsThatError() async {
        AddressStub.set(Self.https, .server)
        let form = makeForm { _ in throw ServerRegistryError.persistenceFailed }
        let status = await connect(form).value
        XCTAssertNil(status)
        XCTAssertEqual(form.message, ServerRegistryError.persistenceFailed.localizedDescription)
        XCTAssertEqual(AddressStub.requested, [Self.https])
    }

    // MARK: Cancelling

    func testCancellingStopsEveryAddressAndSavesNothing() async {
        let form = makeForm()
        let search = connect(form)
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForRequests([Self.https, Self.http])
        search.cancel()

        let status = await search.value
        XCTAssertNil(status)
        XCTAssertNil(form.message)
        await waitForStopped([Self.https, Self.http])
        XCTAssertEqual(AddressStub.requested, [Self.https, Self.http], "No further address is asked")
        XCTAssertEqual(saved, [])
    }

    func testCancellingWhilePlainHTTPWaitsForHTTPSSavesNothing() async {
        AddressStub.set(Self.http, .server)
        let search = connect(makeForm())
        await waitForRequests([Self.https])
        await endPause(ServerAddressSearch.headStart)
        await waitForPause(ServerAddressSearch.grace)
        search.cancel()
        let status = await search.value
        XCTAssertNil(status)
        await waitForStopped([Self.https])
        XCTAssertEqual(saved, [])
    }

    /// Silo's shared version check carries on after a cancellation, so
    /// neither the winner nor Cancel may wait for a check like it.
    func testACheckThatCantBeCancelledHoldsNothingUp() async {
        let (stuck, release) = AsyncStream.makeStream(of: Never.self)
        defer { release.finish() }
        let stubborn = Task { for await _ in stuck {} }
        let https = Self.https
        let pauses = pauses!
        let finished = expectation(description: "The search returned")
        let search = Task {
            let found = await ServerAddressSearch.first(of: [https, Self.http], pause: { await pauses.pause($0) }) { address in
                if address == https { await stubborn.value }
                return address
            }
            finished.fulfill()
            return found.answer
        }
        await waitForPause(ServerAddressSearch.headStart)
        await endPause(ServerAddressSearch.headStart)
        await waitForPause(ServerAddressSearch.grace)
        await endPause(ServerAddressSearch.grace)
        await fulfillment(of: [finished], timeout: 5)
        release.finish()
        let answer = await search.value
        XCTAssertEqual(answer, Self.http)
    }

    // MARK: Helpers

    /// A form whose checks go to the stub and whose saves are only noted.
    private func makeForm(use: ServerAddressForm.Use? = nil) -> ServerAddressForm {
        let session = session!, pauses = pauses!
        return ServerAddressForm(
            locate: { address, provider in
                let name = try await JellyfinConnection.probe(serverURL: address, session: session)
                return ServerProbe(provider: provider, url: address, id: "jellyfin:" + address, fetchedName: name, needsSetup: false)
            },
            use: use ?? { [weak self] server in
                self?.saved.append(server.url)
                return SetupStatus(needsSetup: false)
            },
            pause: { await pauses.pause($0) }
        )
    }

    private func connect(_ form: ServerAddressForm, _ candidates: [String] = ServerAddressSearchTests.all) -> Task<SetupStatus?, Never> {
        Task { await form.savedAnswer(from: candidates, provider: .jellyfin) }
    }

    private func waitForRequests(_ addresses: [String], file: StaticString = #filePath, line: UInt = #line) async {
        await wait("requests to \(addresses)", file: file, line: line) { AddressStub.requested == addresses }
    }

    private func waitForStopped(_ addresses: Set<String>, file: StaticString = #filePath, line: UInt = #line) async {
        await wait("\(addresses) to stop", file: file, line: line) { AddressStub.abandoned == addresses }
    }

    private func waitForPause(_ duration: Duration, file: StaticString = #filePath, line: UInt = #line) async {
        let pauses = pauses!
        await wait("a pause of \(duration)", file: file, line: line) { pauses.count(duration) > 0 }
    }

    private func endPause(_ duration: Duration, file: StaticString = #filePath, line: UInt = #line) async {
        let pauses = pauses!
        await wait("a pause of \(duration) to end", file: file, line: line) { pauses.end(duration) }
    }

    private func wait(_ what: String, file: StaticString, line: UInt, until done: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done() {
            guard ContinuousClock.now < deadline else {
                return XCTFail("Timed out waiting for \(what); asked \(AddressStub.requested)", file: file, line: line)
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Pauses that last until the test ends them, or their task is cancelled.
private final class HeldPauses: @unchecked Sendable {
    // Read and written only while `lock` is held.
    private let lock = NSLock()
    private var started: [Duration] = []
    private var ended = Set<Int>()

    func pause(_ duration: Duration) async {
        let index = lock.withLock {
            started.append(duration)
            return started.count - 1
        }
        while !Task.isCancelled, !lock.withLock({ ended.contains(index) }) {
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Ends the latest pause of this length, or false when none is running.
    func end(_ duration: Duration) -> Bool {
        lock.withLock {
            guard let index = started.lastIndex(of: duration) else { return false }
            return ended.insert(index).inserted
        }
    }

    func count(_ duration: Duration) -> Int {
        lock.withLock { started.filter { $0 == duration }.count }
    }
}

/// Answers by scheme, host and port. An address with no reply set stays
/// silent until `answer` gives it one.
private final class AddressStub: URLProtocol {
    enum Reply {
        case server
        case otherType
        case fails(URLError.Code)
    }

    // Read and written only while `lock` is held.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var silent: [String: AddressStub] = [:]
    nonisolated(unsafe) private static var askedAddresses: [String] = []
    nonisolated(unsafe) private static var abandonedAddresses = Set<String>()

    /// Every address asked, in order.
    static var requested: [String] { lock.withLock { askedAddresses } }
    /// The addresses given up on before they replied.
    static var abandoned: Set<String> { lock.withLock { abandonedAddresses } }

    static func reset() {
        lock.withLock {
            replies = [:]
            silent = [:]
            askedAddresses = []
            abandonedAddresses = []
        }
    }

    static func set(_ address: String, _ reply: Reply) {
        lock.withLock { replies[address] = reply }
    }

    /// Replies to a request that has been left waiting.
    static func answer(_ address: String, _ reply: Reply) {
        lock.withLock { silent.removeValue(forKey: address) }?.send(reply)
    }

    private var address: String {
        guard let url = request.url, let scheme = url.scheme, let host = url.host else { return "" }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let address = address
        let reply = Self.lock.withLock { () -> Reply? in
            Self.askedAddresses.append(address)
            if let reply = Self.replies[address] { return reply }
            Self.silent[address] = self
            return nil
        }
        if let reply { send(reply) }
    }

    override func stopLoading() {
        let address = address
        Self.lock.withLock {
            guard Self.silent[address] === self else { return }
            Self.silent[address] = nil
            Self.abandonedAddresses.insert(address)
        }
    }

    private func send(_ reply: Reply) {
        let body: String
        switch reply {
        case .server: body = #"{"Id":"jf","Version":"10.10.3","ProductName":"Jellyfin Server","ServerName":"Home"}"#
        case .otherType: body = #"{"Id":"emby","Version":"4.9.1.80","ServerName":"Home"}"#
        case .fails(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
