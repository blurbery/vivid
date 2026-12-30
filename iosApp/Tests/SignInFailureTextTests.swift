import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What a first sign-in says when it fails: never that a session ended, and
/// never the transport's own text or an address.
@MainActor
final class SignInFailureTextTests: XCTestCase {
    private let refused = String(localized: "Couldn’t sign in. Check the server address, username and password, then try again.")

    private func text(_ error: Error) -> String { SignInForm.failureMessage(for: error) }

    private func http(_ status: Int, _ body: String? = nil) -> HTTPError { .http(statusCode: status, body: body) }

    func testARefusedPasswordSaysToCheckTheSignIn() {
        XCTAssertEqual(text(EmbyError.signInRequired), refused)
        XCTAssertEqual(text(JellyfinError.signInRequired), refused)
        XCTAssertEqual(text(http(401, #"{"error":"invalid_credentials","message":"Invalid username or password"}"#)), refused)
        // A disabled Jellyfin account, or an address with no sign-in there.
        for status in [400, 403, 404] { XCTAssertEqual(text(http(status)), refused, "\(status)") }
    }

    func testAServersOwnReasonStays() {
        XCTAssertEqual(text(http(403, #"{"error":"user_disabled","message":"User account is disabled"}"#)), "User account is disabled")
        XCTAssertEqual(text(http(429, #"{"message":"Try again in 5 minutes"}"#)), "Try again in 5 minutes")
        XCTAssertEqual(text(EmbyError.accountRestricted), EmbyError.accountRestricted.localizedDescription)
    }

    func testEverythingElseReadsAsItDoesOnAPage() {
        XCTAssertEqual(text(http(500, #"{"message":"An unexpected error occurred"}"#)), ErrorState(http(500)).message)
        XCTAssertEqual(text(http(502)), ErrorState(http(502)).message)
        XCTAssertEqual(text(http(429)), ErrorState(http(429)).message)
        XCTAssertEqual(text(HTTPError.network(underlying: URLError(.timedOut))), ErrorState(URLError(.timedOut)).message)
        XCTAssertEqual(text(URLError(.cannotConnectToHost)), ErrorState(URLError(.cannotConnectToHost)).message)
        XCTAssertEqual(text(ServerRegistryError.persistenceFailed), ServerRegistryError.persistenceFailed.localizedDescription)
        let unreadable = ErrorState(HTTPError.invalidResponse).message
        XCTAssertThrowsError(try JSONSerialization.jsonObject(with: Data("<html>".utf8))) { XCTAssertEqual(text($0), unreadable) }
        XCTAssertThrowsError(try JSONDecoder().decode(LoginResponse.self, from: Data("{}".utf8))) { XCTAssertEqual(text($0), unreadable) }
        XCTAssertEqual(text(CancellationError()), refused)
    }
}
