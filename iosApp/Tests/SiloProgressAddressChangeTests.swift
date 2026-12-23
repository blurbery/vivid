import Security
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Silo saves nothing from a progress report numbered lower than the last one
/// it accepted for that session. A session that carries on after requests
/// move to another of the server's addresses has to keep counting, and any
/// change of identity has to drop the count.
@MainActor
final class SiloProgressAddressChangeTests: XCTestCase {
    private let home = "http://silo-home.invalid"
    private let away = "http://silo-away.invalid/silo"
    private let sessionID = "5e0c2a0e-6d3f-4d6e-9a53-0c9f6f7c1a11"

    func testProgressKeepsSavingAfterMovingToAnotherAddress() async throws {
        let (http, tokens) = await makeClient()
        for position in 1...5 { try await report(Double(position) * 10, to: http) }

        await move(http, tokens, to: away)
        try await report(60, to: http)
        try await http.delete("/api/v1/playback/\(sessionID)")

        let server = SequencedSiloStub.server
        XCTAssertEqual(server.reports.map(\.sequence), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(server.reports.map(\.host).last, "silo-away.invalid")
        XCTAssertEqual(server.position, 60)
        XCTAssertEqual(Set(server.installations), [SequencedSiloStub.installation])
        XCTAssertEqual(server.stops, 1)
    }

    func testMovingBackKeepsCounting() async throws {
        let (http, tokens) = await makeClient()
        try await report(10, to: http)
        await move(http, tokens, to: away)
        try await report(20, to: http)
        await move(http, tokens, to: home)
        try await report(30, to: http)

        XCTAssertEqual(SequencedSiloStub.server.reports.map(\.sequence), [1, 2, 3])
        XCTAssertEqual(SequencedSiloStub.server.position, 30)
    }

    /// The report cancelled by the move isn't sent again, and still loses to
    /// a newer seek if the server only gets to it afterwards.
    func testAReportCaughtByTheMoveNeverReplacesANewerSeek() async throws {
        let (http, tokens) = await makeClient()
        try await report(10, to: http)
        SequencedSiloStub.holdNextReport()
        let path = progressPath
        let caught = Task { try await http.postVoid(path, body: ProgressReport(position: 20, isPaused: false)) }
        try await waitForHeldReport()

        await move(http, tokens, to: away)
        do {
            try await caught.value
            XCTFail("A report cancelled by the move must not succeed")
        } catch HTTPError.requestIdentityChanged {}
        XCTAssertEqual(SequencedSiloStub.server.reports.map(\.position), [10])

        try await report(500, to: http)
        SequencedSiloStub.deliverHeldReport()

        let server = SequencedSiloStub.server
        XCTAssertEqual(server.reports.map(\.sequence), [1, 3, 2])
        XCTAssertEqual(server.position, 500)
    }

    /// The new address keeps the server's ID but is another installation,
    /// without the session. Whichever request is first after the move gets
    /// the missing-session answer that starts a new session, not a 409.
    func testAnotherInstallationAfterTheMoveReportsTheSessionMissing() async throws {
        for first in ["progress", "replan", "stop"] {
            let (http, tokens) = await makeClient()
            try await report(10, to: http)
            SequencedSiloStub.changeInstallation(keepsSession: false)
            await move(http, tokens, to: away)
            do {
                switch first {
                case "progress": try await report(20, to: http)
                case "replan": try await http.postVoid("/api/v1/playback/\(sessionID)/replan", body: ["position_seconds": 20.0] as [String: Double])
                default: try await http.delete("/api/v1/playback/\(sessionID)")
                }
                XCTFail("The new installation doesn't have the session: \(first)")
            } catch {
                XCTAssertTrue(PlaybackSessionBridge.isPlaybackSessionMissing(error), "\(first): \(error)")
            }
            XCTAssertEqual(SequencedSiloStub.server.installations,
                           [SequencedSiloStub.installation, SequencedSiloStub.otherInstallation], first)
        }
    }

    /// A 409 costs one report. The next reads the installation again and
    /// carries on counting, and another session is left alone.
    func testARefusedInstallationIsReadAgainForThatSessionOnly() async throws {
        let (http, _) = await makeClient()
        await http.seedSiloSession("other-session", sequence: 4)
        try await report(10, to: http)
        try await report(20, to: http)
        SequencedSiloStub.changeInstallation(keepsSession: true)

        do {
            try await report(30, to: http)
            XCTFail("The old installation must be refused")
        } catch HTTPError.http(let status, _) {
            XCTAssertEqual(status, 409)
        }
        // Refused once and not resent.
        XCTAssertEqual(SequencedSiloStub.server.installations.count, 3)
        let other = await http.installation(ofSiloSession: "other-session")
        XCTAssertEqual(other, SequencedSiloStub.installation)

        try await report(500, to: http)
        let server = SequencedSiloStub.server
        XCTAssertEqual(server.installations.last, SequencedSiloStub.otherInstallation)
        XCTAssertEqual(server.reports.map(\.sequence), [1, 2, 4])
        XCTAssertEqual(server.position, 500)
        let otherCount = await http.sequence(ofSiloSession: "other-session")
        XCTAssertEqual(otherCount, 4)
    }

    /// Every identity change uses the plain cancellation pass.
    func testAnIdentityChangeDropsTheCount() async throws {
        let (http, tokens) = await makeClient()
        try await report(10, to: http)
        try await report(20, to: http)
        await move(http, tokens, to: away)
        let kept = await http.sequence(ofSiloSession: sessionID)
        XCTAssertEqual(kept, 2)

        let taken = await http.beginIdentityTransition()
        let lease = try XCTUnwrap(taken)
        await http.cancelInFlightRequests()
        await tokens.setProfileId("profile-b")
        await http.endIdentityTransition(lease)

        let dropped = await http.sequence(ofSiloSession: sessionID)
        XCTAssertNil(dropped)
    }

    /// The registry's own move, through the client the app uses.
    func testTheRegistrysAddressMoveKeepsTheCount() async throws {
        let session = UUID().uuidString.lowercased()
        let registry = try makeRegistry(activeServer: "server-\(session)")
        await HTTPClient.shared.seedSiloSession(session, sequence: 5)

        let moved = await registry.useAddress(away, forServerID: "server-\(session)")
        XCTAssertTrue(moved)
        let kept = await HTTPClient.shared.sequence(ofSiloSession: session)
        XCTAssertEqual(kept, 5)

        await HTTPClient.shared.cancelInFlightRequests()
        let dropped = await HTTPClient.shared.sequence(ofSiloSession: session)
        XCTAssertNil(dropped)
    }

    // MARK: Helpers

    private var progressPath: String { "/api/v1/playback/\(sessionID)/progress" }

    private func report(_ position: Double, to http: HTTPClient) async throws {
        try await http.postVoid(progressPath, body: ProgressReport(position: position, isPaused: false))
    }

    /// What `ServerRegistry.useAddress` does to the client.
    private func move(_ http: HTTPClient, _ tokens: TokenStore, to address: String) async {
        guard let lease = await http.beginIdentityTransition() else { return XCTFail("No transition") }
        await http.cancelInFlightRequests(keepingSiloPlaybackSessions: true)
        await tokens.setServerUrl(address)
        await http.endIdentityTransition(lease)
    }

    private func waitForHeldReport() async throws {
        for _ in 0..<200 {
            if SequencedSiloStub.isHoldingReport { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The report never reached the server")
        throw CancellationError()
    }

    private func makeClient() async -> (HTTPClient, TokenStore) {
        SequencedSiloStub.reset()
        let name = "SiloProgressAddressChangeTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl(home)
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SequencedSiloStub.self]
        let session = URLSession(configuration: configuration)
        addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            Self.deleteKeychainItems(service: name)
        }
        return (HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens), tokens)
    }

    /// A registry of the test's own, loaded with `id` already active so the
    /// shared token store never switches server.
    private func makeRegistry(activeServer id: String) throws -> ServerRegistry {
        let name = "SiloProgressAddressChangeTests." + UUID().uuidString
        let suite = UserDefaults(suiteName: name)!
        addTeardownBlock {
            UserDefaults().removePersistentDomain(forName: name)
            Self.deleteKeychainItems(service: name)
        }
        let defaults = SharedDefaults(suite: suite, standard: suite)
        let keychain = SharedKeychain(service: name, accessGroup: nil)
        func load() -> ServerRegistry {
            ServerRegistry(defaults: defaults, keychain: keychain,
                           launchPreferences: ProfileLaunchPreferences(defaults: defaults))
        }
        let entry = ServerEntry(id: id, url: home, fetchedName: nil, lastUsedAt: .distantPast, alternateURLs: [away])
        XCTAssertNotNil(load().addOrUpdate(entry))
        #if os(tvOS)
        defaults.set(id, forKey: SharedStorage.activeServerIdKey)
        #else
        let key = "vividServerRegistry.v1"
        let data = try XCTUnwrap(defaults.data(forKey: key))
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        saved["activeServerId"] = id
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)
        #endif
        let registry = load()
        XCTAssertEqual(registry.activeServerId, id)
        return registry
    }

    private nonisolated static func deleteKeychainItems(service: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

private extension HTTPClient {
    func sequence(ofSiloSession id: String) -> Int? { siloPlaybackSessions[id]?.sequence }

    func installation(ofSiloSession id: String) -> String? { siloPlaybackSessions[id]?.installation }

    func seedSiloSession(_ id: String, sequence: Int) {
        siloPlaybackSessions[id] = (SequencedSiloStub.installation, sequence)
    }
}

/// One v2 Silo server that answers at every address, with its rule for
/// progress: only a sequence above the last accepted one is saved, and a
/// lower one is still answered with a 200.
private final class SequencedSiloStub: URLProtocol {
    static let installation = "7c1f0f0e-3b57-4a7c-8f43-2f7b0d8a9e55"
    static let otherInstallation = "b8a4d6c2-91e7-4f0b-a5d3-6e2c7f1b0a94"

    struct Report {
        let host: String
        let sequence: Int
        let position: Double
    }

    struct Server {
        /// Every report that reached the server, in order, saved or not.
        var reports: [Report] = []
        /// The installation each playback write named, refused or not.
        var installations: [String] = []
        var installation = SequencedSiloStub.installation
        var hasSession = true
        var stops = 0
        var lastSequence = 0
        var position: Double?
        var holdsNext = false
        var held: Report?

        mutating func receive(_ report: Report) -> String {
            reports.append(report)
            guard report.sequence > lastSequence else { return "stale_sample" }
            lastSequence = report.sequence
            position = report.position
            return "applied"
        }
    }

    private static let state = Mutex(Server())

    static var server: Server { state.withLock { $0 } }
    static var isHoldingReport: Bool { state.withLock { $0.held != nil } }

    static func reset() { state.withLock { $0 = Server() } }

    static func changeInstallation(keepsSession: Bool) {
        state.withLock {
            $0.installation = otherInstallation
            $0.hasSession = keepsSession
        }
    }

    /// The next report gets no answer until `deliverHeldReport`.
    static func holdNextReport() { state.withLock { $0.holdsNext = true } }

    static func deliverHeldReport() {
        state.withLock { server in
            guard let report = server.held else { return }
            server.held = nil
            _ = server.receive(report)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/api/v2/system/info") { return answer(200, #"{"api_major":2}"#) }
        if path.hasSuffix("/api/v2/playback/capabilities") {
            return answer(200, #"{"installation_id":"\#(Self.server.installation)","state":"available","allowed":true}"#)
        }
        let body = (try? JSONSerialization.jsonObject(with: Self.body(of: request))) as? [String: Any] ?? [:]
        let installation = body["installation_id"] as? String ?? ""
        let (current, hasSession) = Self.state.withLock {
            $0.installations.append(installation)
            return ($0.installation, $0.hasSession)
        }
        guard installation == current else {
            return answer(409, #"{"type":"https://siloserver.org/docs/api/v2/problems/installation_changed","status":409}"#)
        }
        guard hasSession else {
            return answer(404, #"{"type":"https://siloserver.org/docs/api/v2/problems/not_found","status":404,"detail":"Playback session not found"}"#)
        }
        if request.httpMethod == "DELETE" {
            Self.state.withLock { $0.stops += 1 }
            return answer(200, #"{"outcome":"stopped"}"#)
        }
        guard path.hasSuffix("/progress"), let sequence = body["sequence"] as? Int, let position = body["position"] as? Double else {
            return answer(422, "{}")
        }
        let report = Report(host: request.url?.host ?? "", sequence: sequence, position: position)
        let outcome = Self.state.withLock { server -> String? in
            if server.holdsNext {
                server.holdsNext = false
                server.held = report
                return nil
            }
            return server.receive(report)
        }
        if let outcome { answer(200, #"{"outcome":"\#(outcome)"}"#) }
    }

    private func answer(_ status: Int, _ body: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// A session hands a protocol the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
