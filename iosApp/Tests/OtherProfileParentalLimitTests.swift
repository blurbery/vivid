import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// A parental limit on the signed-in Emby or Jellyfin account keeps its
/// search to its own library, and so does not knowing yet.
final class OtherProfileParentalLimitTests: XCTestCase {
    override func tearDown() {
        ParentalLimitStub.reply.withLock { $0 = (500, "") }
        super.tearDown()
    }

    func testWhatEachServersUserRecordMeans() async {
        let cases: [(String, Bool?)] = [
            (#"{"Policy":{"MaxParentalRating":8,"BlockUnratedItems":[]}}"#, true),
            (#"{"Policy":{"MaxParentalRating":0}}"#, true),
            (#"{"Policy":{"BlockUnratedItems":["Movie"]}}"#, true),
            (#"{"Policy":{"MaxParentalRating":null,"BlockUnratedItems":["Series"]}}"#, true),
            (#"{"Policy":{"MaxParentalRating":null,"BlockUnratedItems":[]}}"#, false),
            (#"{"Policy":{"IsAdministrator":true}}"#, false),
            (#"{"Name":"viewer"}"#, nil),
            ("<html>", nil),
        ]
        for (body, expected) in cases {
            ParentalLimitStub.reply.withLock { $0 = (200, body) }
            let (emby, jellyfin) = await limits()
            XCTAssertEqual(emby, expected, "Emby \(body)")
            XCTAssertEqual(jellyfin, expected, "Jellyfin \(body)")
        }
        for status in [401, 403, 500] {
            ParentalLimitStub.reply.withLock { $0 = (status, #"{"Policy":{}}"#) }
            let (emby, jellyfin) = await limits()
            XCTAssertNil(emby, "\(status)")
            XCTAssertNil(jellyfin, "\(status)")
        }
        XCTAssertEqual(ParentalLimitStub.lastPaths.withLock { $0 }, ["/emby/Users/user-1", "/Users/user-1"])
    }

    func testOnlyALimitIsKeptAndOnlyForItsSignIn() async {
        let signIn = Mutex(Self.auth("emby:one"))
        let answers = Mutex<[Bool?]>([nil, false, true, false])
        let asked = Mutex(0)
        let limit = OtherProfileParentalLimit(
            signIn: { signIn.withLock { $0 } },
            read: { _ in
                asked.withLock { $0 += 1 }
                return answers.withLock { $0.removeFirst() }
            }
        )
        let unknown = await limit.isLimited(serverID: "emby:one")
        XCTAssertNil(unknown)
        let first = await limit.isLimited(serverID: "emby:one")
        XCTAssertEqual(first, false)
        // A limit set since then counts at the next search, and is kept.
        let set = await limit.isLimited(serverID: "emby:one")
        let kept = await limit.isLimited(serverID: "emby:one")
        XCTAssertEqual([set, kept], [true, true])
        XCTAssertEqual(asked.withLock { $0 }, 3)

        // Another account on the same server is asked for itself.
        signIn.withLock { $0 = Self.auth("emby:one") }
        let other = await limit.isLimited(serverID: "emby:one")
        XCTAssertEqual(other, false)
        // The live session isn't this profile's.
        let elsewhere = await limit.isLimited(serverID: "emby:two")
        XCTAssertNil(elsewhere)
        XCTAssertEqual(asked.withLock { $0 }, 4)
    }

    func testAnAnswerThatArrivesAfterASwitchIsDropped() async {
        let signIn = Mutex(Self.auth("emby:one"))
        let limit = OtherProfileParentalLimit(
            signIn: { signIn.withLock { $0 } },
            read: { _ in
                signIn.withLock { $0 = Self.auth("emby:one") }
                return false
            }
        )
        let answer = await limit.isLimited(serverID: "emby:one")
        XCTAssertNil(answer)
    }

    // MARK: Helpers

    private static func auth(_ serverID: String) -> CapturedOrdinaryRequestAuth {
        CapturedOrdinaryRequestAuth(
            account: RefreshAccountIdentity(serverId: serverID, serverURL: "https://media.example.test", credentialGenerationID: UUID()),
            credentialOwner: .persistentServer(serverId: serverID), accessToken: "token", profileId: "user-1", profileToken: nil
        )
    }

    private func limits() async -> (Bool?, Bool?) {
        ParentalLimitStub.lastPaths.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ParentalLimitStub.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let emby = await EmbyConnection(serverURL: "https://media.example.test", token: "token", userID: "user-1", identity: nil,
                                        sessionOverride: session).hasParentalLimit()
        let jellyfin = await JellyfinConnection(serverURL: "https://media.example.test", token: "token", userID: "user-1", identity: nil,
                                                sessionOverride: session).hasParentalLimit()
        return (emby, jellyfin)
    }
}

private final class ParentalLimitStub: URLProtocol {
    static let reply = Mutex<(Int, String)>((500, ""))
    static let lastPaths = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body) = Self.reply.withLock { $0 }
        Self.lastPaths.withLock { $0.append(request.url?.path ?? "") }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
