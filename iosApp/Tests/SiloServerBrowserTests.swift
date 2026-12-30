import Network
import SwiftUI
import Synchronization
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The servers the address page lists from the home network. Announcements,
/// addresses and identity checks are all stand-ins: nothing here browses.
@MainActor
final class SiloServerBrowserTests: XCTestCase {
    private let home = "http://192.168.1.20:8090"

    private func announcement(_ name: String, id: String) throws -> SiloServerBrowser.Announcement {
        try XCTUnwrap(SiloServerBrowser.announcement(from: .service(name: name, type: "_silo._tcp", domain: "local.", interface: nil), serverID: id))
    }

    /// Runs a browser over `lists`, then ends it as closing the page would.
    private func servers(_ lists: [[SiloServerBrowser.Announcement]], addresses: [String: String],
                         identities: [String: String]) async -> [NearbySiloServer] {
        let browser = SiloServerBrowser(
            announcements: {
                AsyncStream { report in lists.forEach { report.yield($0) } }
            },
            resolve: { endpoint in
                guard case .service(let name, _, _, _) = endpoint else { return nil }
                return addresses[name]
            },
            identify: { identities[$0] }
        )
        let run = Task { await browser.run() }
        try? await Task.sleep(for: .milliseconds(200))
        run.cancel()
        await run.value
        return browser.servers
    }

    func testAServerIsListedOnlyOnceItsAddressAnswersAsIt() async throws {
        let real = try announcement("Living Room", id: "a")
        let other = try announcement("Somewhere Else", id: "b")
        let silent = try announcement("Gone", id: "c")
        let found = await servers([[real, other, silent]], addresses: ["Living Room": home, "Somewhere Else": "http://192.168.1.21:8090"],
                                  identities: [home: "a", "http://192.168.1.21:8090": "not-b"])
        XCTAssertEqual(found, [NearbySiloServer(id: "a", name: "Living Room", address: home)])
    }

    func testOneServerAnnouncedTwiceIsListedOnce() async throws {
        let first = try announcement("Silo", id: "a"), second = try announcement("Silo (2)", id: "a")
        let found = await servers([[first], [first, second]], addresses: ["Silo": home, "Silo (2)": "http://192.168.1.21:8090"],
                                  identities: [home: "a", "http://192.168.1.21:8090": "a"])
        XCTAssertEqual(found.count, 1)
    }

    func testAServerThatStopsAnnouncingStaysListed() async throws {
        let server = try announcement("Silo", id: "a")
        let found = await servers([[server], []], addresses: ["Silo": home], identities: [home: "a"])
        XCTAssertEqual(found.map(\.id), ["a"])
    }

    /// After a change of network the page comes back and looks again.
    func testComingBackConfirmsTheAddressAgain() async throws {
        let server = try announcement("Silo", id: "a")
        let addresses = ["http://192.168.1.20:8090", "http://10.0.0.5:8090"]
        let runs = Mutex(0)
        let browser = SiloServerBrowser(
            announcements: { AsyncStream { $0.yield([server]) } },
            resolve: { _ in addresses[runs.withLock { $0 }] },
            identify: { _ in "a" }
        )
        for (index, address) in addresses.enumerated() {
            runs.withLock { $0 = index }
            let run = Task { await browser.run() }
            try await Task.sleep(for: .milliseconds(200))
            run.cancel()
            await run.value
            XCTAssertEqual(browser.servers, [NearbySiloServer(id: "a", name: "Silo", address: address)])
        }
    }

    /// The device may be on another network when it comes back.
    func testTheBackgroundEmptiesTheList() async throws {
        let server = try announcement("Silo", id: "a")
        let browser = SiloServerBrowser(announcements: { AsyncStream { $0.yield([server]) } }, resolve: { _ in "http://10.0.0.5:8090" },
                                        identify: { _ in "a" })
        let run = Task { await browser.follow(.active) }
        try await Task.sleep(for: .milliseconds(200))
        run.cancel()
        await run.value
        // The Local Network question only makes Vivid inactive.
        await browser.follow(.inactive)
        XCTAssertEqual(browser.servers.count, 1)
        await browser.follow(.background)
        XCTAssertTrue(browser.servers.isEmpty)
    }

    func testANoisyNetworkCantFillThePage() async throws {
        let many = try (0..<40).map { try announcement("Server \($0)", id: "\($0)") }
        var addresses: [String: String] = [:], identities: [String: String] = [:]
        for index in 0..<40 {
            addresses["Server \(index)"] = "http://192.168.1.\(index):8090"
            identities["http://192.168.1.\(index):8090"] = "\(index)"
        }
        let found = await servers([many], addresses: addresses, identities: identities)
        XCTAssertEqual(found.count, SiloServerBrowser.limit)
    }

    func testAnAnnouncementNeedsAnIDAndAPrintableName() throws {
        let endpoint = NWEndpoint.service(name: "Den\n\u{0}", type: "_silo._tcp", domain: "local.", interface: nil)
        XCTAssertNil(SiloServerBrowser.announcement(from: endpoint, serverID: nil))
        XCTAssertNil(SiloServerBrowser.announcement(from: endpoint, serverID: ""))
        XCTAssertEqual(SiloServerBrowser.announcement(from: endpoint, serverID: "a")?.name, "Den")
        XCTAssertEqual(try announcement(" ", id: "a").name, "Silo")
    }

    func testOnlyAPrivateAddressIsUsed() throws {
        func address(_ host: String) throws -> String? {
            SiloServerBrowser.httpAddress(of: .hostPort(host: .ipv4(try XCTUnwrap(IPv4Address(host))), port: 8090))
        }
        for host in ["192.168.1.20", "10.0.0.5", "172.16.0.1", "172.31.255.1", "169.254.3.4"] {
            XCTAssertEqual(try address(host), "http://\(host):8090")
        }
        for host in ["8.8.8.8", "172.32.0.1", "192.169.1.1", "127.0.0.1"] { XCTAssertNil(try address(host), host) }
        XCTAssertNil(SiloServerBrowser.httpAddress(of: .hostPort(host: .name("silo.example.test", nil), port: 8090)))
        XCTAssertNil(SiloServerBrowser.httpAddress(of: nil))
    }

    func testChoosingAServerIsTypingItsAddress() throws {
        let form = ServerAddressForm()
        form.port = "1"
        form.protocolChoice = .https
        form.fill(from: NearbySiloServer(id: "a", name: "Silo", address: home))
        let candidates = ServerAddressForm.candidates(typed: form.address, portField: form.port, choice: form.protocolChoice,
                                                      provider: .silo, spelling: { $0 })
        XCTAssertEqual(try candidates.get(), [home])
    }
}
