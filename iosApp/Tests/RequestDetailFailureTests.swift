import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

@MainActor
final class RequestDetailFailureTests: XCTestCase {
    private let connectionChanged = "This account's connection changed. Open the title again from Search."

    func testCancelledLoadsReadAsAConnectionChange() {
        let identityChanged: [Error] = [
            HTTPError.requestIdentityChanged, HTTPError.network(underlying: URLError(.cancelled)),
        ]
        for error: Error in [CancellationError(), URLError(.cancelled)] + identityChanged {
            let state = RequestDetailModel.loadFailureState(for: error)
            XCTAssertNil(state.statusCode)
            XCTAssertEqual(state.message, connectionChanged)
        }
    }

    func testOtherLoadFailuresKeepTheirMessage() {
        let state = RequestDetailModel.loadFailureState(for: TVSeerrError(message: "Seerr returned an invalid response."))
        XCTAssertNil(state.statusCode)
        XCTAssertEqual(state.message, "Seerr returned an invalid response.")
    }

    func testCancelledSubmitsReadAsAConnectionChange() {
        XCTAssertEqual(RequestDetailModel.submitFailureMessage(for: CancellationError()), connectionChanged)
        XCTAssertEqual(RequestDetailModel.submitFailureMessage(for: URLError(.cancelled)), connectionChanged)
        XCTAssertEqual(
            RequestDetailModel.submitFailureMessage(for: TVSeerrError(message: "This title has already been requested.")),
            "This title has already been requested."
        )
    }

    /// Silo's refusals keep the server's own words.
    func testSiloRefusalsShowTheServerDetail() {
        let body = #"{"type":"https://siloserver.org/docs/api/v2/problems/conflict","title":"Conflict","status":409,"detail":"The media already has an active request.","instance":"urn:silo:request:1"}"#
        XCTAssertEqual(
            RequestDetailModel.submitFailureMessage(for: HTTPError.http(statusCode: 409, body: body)),
            "The media already has an active request."
        )
    }
}
