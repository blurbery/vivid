import Foundation
import Security
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A Silo server's rules for one title's saved position, read from Silo's
/// source: a v2 server's (`StopPlaybackV2`, `finishStop`, `commitStopProgress`)
/// and those of a v1 one from before v2 (`HandleStopPlayback`).
///
/// - A session is where it was asked to start until something is reported.
/// - A position of zero, or one under the server's minimum (5% unless changed), is never saved.
/// - A v2 stop can carry a last sample. Without one it saves where the last
///   report put the session, or where it started.
/// - A v1 stop reads no body, and saves where the session is.
struct FakeSilo {
    struct Saved: Equatable {
        var file: Int
        var position: Double
    }

    private struct Session {
        var file: Int
        var position: Double
        var sequence = 0
        var sample: Double?
    }

    /// What becomes of a request on its way. A proxy answers for one that's
    /// lost, so the app's own connection monitor isn't told anything.
    enum Fate: CaseIterable { case answered, lost, replyLost }

    static let duration: Double = 7_200
    /// The share of the title a server saves nothing in.
    var minimum = 0.05
    var isV2 = true
    var saved: Saved
    /// The fate of each playback write in turn; the rest are answered.
    var fates: [Fate] = []
    /// The answer to the next replan, and the file it moves the session to.
    var replan: (body: Data, file: Int)?
    private(set) var stopped: [String] = []
    private(set) var writes: [String] = []
    private var sessions: [String: Session] = [:]

    init(saved: Saved) { self.saved = saved }

    var open: [String] { sessions.keys.sorted() }

    mutating func start(_ id: String, file: Int, at position: Double) {
        sessions[id] = Session(file: file, position: position)
    }

    private mutating func save(_ position: Double, of file: Int) {
        guard position > 0, position >= Self.duration * minimum else { return }
        saved = Saved(file: file, position: position)
    }

    /// Ends what's still open, as the server does once it's idle.
    mutating func expire() {
        for (id, session) in sessions {
            // v2 saves nothing for a session that never reported.
            if let position = isV2 ? session.sample : session.position { save(position, of: session.file) }
            sessions[id] = nil
        }
    }

    /// The reply, or nil when none arrives.
    mutating func receive(_ method: String, _ path: String, _ body: [String: Any]) -> (Int, Data)? {
        let parts = path.split(separator: "/").map(String.init)
        guard let id = parts.first(where: { sessions[$0] != nil || stopped.contains($0) }) else { return (404, Data("{}".utf8)) }
        let fate = fates.isEmpty ? Fate.answered : fates.removeFirst()
        let position = (body["position"] as? NSNumber)?.doubleValue
        writes.append("\(method == "DELETE" ? "stop" : parts.last ?? "")\(position.map { "@\(Int($0))" } ?? "")")
        guard fate != .lost else { return nil }
        var reply = (404, Data("{}".utf8))
        if var session = sessions[id] {
            let sequence = (body["sequence"] as? NSNumber)?.intValue
            reply = (200, Data("{}".utf8))
            if method == "DELETE" {
                if isV2, let position, let sequence, sequence > session.sequence { session.sample = position }
                save(isV2 ? session.sample ?? session.position : session.position, of: session.file)
                sessions[id] = nil
                stopped.append(id)
            } else if path.hasSuffix("/progress"), let position {
                if isV2 {
                    guard let sequence, sequence > session.sequence else { return reply }
                    session.sequence = sequence
                }
                (session.position, session.sample) = (position, position)
                sessions[id] = session
                save(position, of: session.file)
            } else if path.hasSuffix("/replan"), let replan {
                session.file = replan.file
                if let target = (body["position_seconds"] as? NSNumber)?.doubleValue { session.position = target }
                sessions[id] = session
                reply = (200, replan.body)
            }
        }
        return fate == .replyLost ? nil : reply
    }
}

/// Requests to a `FakeSilo`, through Vivid's own client.
final class FakeSiloTransport: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = FakeSilo(saved: .init(file: 2, position: 3_600))

    static var server: FakeSilo {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    /// Each change on its own, so one in flight isn't overwritten.
    @discardableResult
    static func with<T>(_ change: (inout FakeSilo) -> T) -> T { lock.withLock { change(&stored) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/system/info") {
            return Self.server.isV2 ? answer(200, Data(#"{"api_major":2}"#.utf8)) : answer(404, Data("{}".utf8))
        }
        if path.hasSuffix("/playback/capabilities") {
            return answer(200, Data(#"{"installation_id":"installation","state":"available","allowed":true}"#.utf8))
        }
        if path.hasSuffix("/route-events") { return answer(200, Data("{}".utf8)) }
        let body = (try? JSONSerialization.jsonObject(with: body())) as? [String: Any] ?? [:]
        let method = request.httpMethod ?? "GET"
        let reply = Self.with { $0.receive(method, path, body) }
        answer(reply?.0 ?? 503, reply?.1 ?? Data("{}".utf8))
    }

    private func answer(_ status: Int, _ data: Data) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func body() -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    /// The app's API pointed here, signed in with details of its own.
    @MainActor
    static func api(in test: XCTestCase) async throws -> VividAPI {
        let name = "FakeSilo." + UUID().uuidString
        let suite = try XCTUnwrap(UserDefaults(suiteName: name))
        let tokens = TokenStore(keychain: SharedKeychain(service: name, accessGroup: nil),
                                defaults: SharedDefaults(suite: suite, standard: suite))
        await tokens.switchActiveServer(serverId: "server-a")
        await tokens.setServerUrl("http://silo-home.invalid")
        await tokens.setProfileId("profile-a")
        await tokens.saveTokens(accessToken: "fake", refreshToken: "dummy")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeSiloTransport.self]
        let session = URLSession(configuration: configuration)
        test.addTeardownBlock {
            session.invalidateAndCancel()
            UserDefaults().removePersistentDomain(forName: name)
            SecItemDelete([
                kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: name,
                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
            ] as CFDictionary)
        }
        return VividAPI(http: HTTPClient(apiDiscovery: SiloAPIDiscovery(), session: session, tokenStore: tokens),
                        tokenStore: tokens)
    }

    /// Every order of `count` requests being answered, lost, or answered
    /// with the reply lost.
    static func fates(_ count: Int) -> [[FakeSilo.Fate]] {
        (0..<count).reduce([[]]) { orders, _ in orders.flatMap { order in FakeSilo.Fate.allCases.map { order + [$0] } } }
    }
}

extension PlaybackSessionBridge {
    /// Makes `id` the Silo session playing, on `api`'s server.
    func playSilo(_ id: String, on api: VividAPI, attempt: SiloAttempt? = nil) {
        playbackAPI = api
        activeProtocolV3 = attempt
        adoptSession(PlaybackSessionResponse(
            sessionId: id, userId: nil, profileId: nil, mediaFileId: nil, playMethod: "DirectPlay", position: 0,
            isPaused: false, streamUrl: "", audioTrackIndex: nil, durationSeconds: FakeSilo.duration, subtitleUrls: nil,
            playbackInfo: nil))
    }
}
