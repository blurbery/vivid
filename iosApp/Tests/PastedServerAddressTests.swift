import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// An address copied from the server's web app is tried as it is, then
/// without the web app's ending, never on another scheme, and the one that
/// answered is saved.
@MainActor
final class PastedServerAddressTests: XCTestCase {
    private func candidates(_ typed: String, provider: MediaServerProvider = .emby, choice: ServerProtocolChoice = .auto) -> [String] {
        let result = ServerAddressForm.candidates(typed: typed, portField: "", choice: choice, provider: provider, spelling: { $0 })
        return (try? result.get()) ?? []
    }

    func testTheWebAppsEndingComesOff() {
        func shortened(_ address: String) -> String? { ServerAddressForm.withoutWebAppPath(address) }
        XCTAssertEqual(shortened("http://192.168.1.10:8096/web/index.html#!/home"), "http://192.168.1.10:8096")
        XCTAssertEqual(shortened("http://192.168.1.10:8096/web/"), "http://192.168.1.10:8096")
        XCTAssertEqual(shortened("https://media.example.test/WEB/index.html?x=1"), "https://media.example.test")
        XCTAssertEqual(shortened("https://media.example.test/jellyfin/web/#/details?id=1"), "https://media.example.test/jellyfin")
        XCTAssertEqual(shortened("https://media.example.test/web/media/web/index.html"), "https://media.example.test/web/media")
        for address in ["https://media.example.test", "https://web.example.test/jellyfin", "https://media.example.test/website/index.html",
                        // Another path after it is a server's own.
                        "https://media.example.test/web/family", "https://media.example.test/web/index.html/x"] {
            XCTAssertNil(shortened(address), address)
        }
    }

    /// Apple TV's Settings form asks these itself. A server's address can't
    /// carry the page the browser was on, so even its own path goes without.
    func testAppleTVAsksBothAddressesWithoutTheBrowsersPage() {
        XCTAssertEqual(ServerAddressForm.browserAddresses("https://media.example.test/web/?a=1#!/home"),
                       ["https://media.example.test/web", "https://media.example.test"])
        XCTAssertEqual(ServerAddressForm.browserAddresses("https://media.example.test/jellyfin"), ["https://media.example.test/jellyfin"])
    }

    func testThePastedAddressIsTriedFirstAndKeepsItsScheme() {
        XCTAssertEqual(candidates("https://media.example.test/jellyfin/web/index.html#!/home"),
                       ["https://media.example.test/jellyfin/web/index.html", "https://media.example.test/jellyfin"])
        XCTAssertEqual(candidates("media.example.test/web"), ["https://media.example.test/web", "https://media.example.test"],
                       "A public host stays on HTTPS")
        XCTAssertEqual(candidates("192.168.1.10/web"), [
            "https://192.168.1.10/web", "http://192.168.1.10/web", "http://192.168.1.10:8096/web",
            "https://192.168.1.10", "http://192.168.1.10", "http://192.168.1.10:8096",
        ])
        XCTAssertEqual(candidates("https://nas/web", provider: .silo), ["https://nas/web", "http://nas:8090/web", "https://nas"],
                       "An address copied with https:// is never shortened onto plain HTTP")
        XCTAssertEqual(candidates("https://media.example.test/jellyfin"), ["https://media.example.test/jellyfin"])
        XCTAssertEqual(candidates("https://media.example.test/web/index.html", choice: .http),
                       ["http://media.example.test/web/index.html", "http://media.example.test"], "HTTP was picked for it")
    }

    /// Add Profile on iPhone and iPad signs in at a single address.
    func testAddProfileSignsInWhereTheServerAnswers() async {
        func answer(_ typed: String, at working: String?) async -> String {
            await ServerAddressForm.answering(typed, provider: .jellyfin) { $0 == working ? $1 : nil }
        }
        let pasted = "https://media.example.test/web/index.html#!/home"
        let (root, own, none) = await (answer(pasted, at: "https://media.example.test"),
                                       answer(pasted, at: "https://media.example.test/web/index.html"), answer(pasted, at: nil))
        XCTAssertEqual(root, "https://media.example.test")
        XCTAssertEqual(own, "https://media.example.test/web/index.html")
        XCTAssertEqual(none, pasted, "the sign-in says what went wrong")
        let plain = await answer("https://media.example.test", at: "elsewhere")
        XCTAssertEqual(plain, "https://media.example.test")
    }

    func testTheAddressThatAnsweredIsSaved() async {
        var asked: [String] = [], saved: [String] = []
        func form(answersAt working: String) -> ServerAddressForm {
            ServerAddressForm(
                locate: { address, provider in
                    asked.append(address)
                    guard address == working else { throw HTTPError.http(statusCode: 404, body: nil) }
                    return ServerProbe(provider: provider, url: address, id: "id", fetchedName: nil, needsSetup: false)
                },
                use: { saved.append($0.url); return SetupStatus(needsSetup: false) },
                isSaved: { _, _ in false },
                pause: { try? await Task.sleep(for: $0) }
            )
        }
        let typed = candidates("http://192.168.1.10:8096/web/index.html#!/home")
        let status = await form(answersAt: "http://192.168.1.10:8096").savedAnswer(from: typed, provider: .emby)
        XCTAssertNotNil(status)
        XCTAssertEqual(asked, ["http://192.168.1.10:8096/web/index.html", "http://192.168.1.10:8096"])
        XCTAssertEqual(saved, ["http://192.168.1.10:8096"])

        // A reverse proxy that really serves it under /web keeps its address.
        saved = []
        _ = await form(answersAt: "https://media.example.test/web").savedAnswer(
            from: candidates("https://media.example.test/web"), provider: .jellyfin)
        XCTAssertEqual(saved, ["https://media.example.test/web"])
    }

    func testTheFormsWords() {
        XCTAssertEqual(ServerAddressForm.usualPort(for: .silo), 8090)
        XCTAssertEqual(ServerAddressForm.usualPort(for: .emby), 8096)
        XCTAssertEqual(ServerAddressForm.usualPort(for: .jellyfin), 8096)
        for skipped in [true, false] {
            XCTAssertFalse(ServerAddressForm.unreachableMessage(for: .emby, skippedPlainHTTP: skipped).contains("a Emby"))
        }
    }
}
