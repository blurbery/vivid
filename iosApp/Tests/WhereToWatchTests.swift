import XCTest
@testable import Vivid

/// The panel a shared link opens over the title's page.
@MainActor
final class WhereToWatchTests: XCTestCase {
    func testOnlyAppleTVsAreOfferedAndABusyOneSaysWhatItPlays() async {
        let service = Service(devices: [
            device("me", "iPhone", "ios"), device("phone", "iPhone", "ios"), device("b", "Living Room", "tvos"),
            device("a", "Bedroom", "tvos", playing: "severance"), device("roku", "Den", "roku"),
        ])
        let model = WhereToWatchModel(service: service, titleName: { $0 == "severance" ? "Severance" : nil })
        let offers = await model.load()
        XCTAssertTrue(offers)
        XCTAssertEqual(model.screens, [
            .init(id: "a", name: "Bedroom", playing: "Severance"), .init(id: "b", name: "Living Room", playing: nil),
        ])
        let started = await model.start(on: model.screens[0]) { self.title }
        XCTAssertFalse(started, "it's playing something")
        XCTAssertEqual(service.launches, [])
    }

    func testTwoTVsWithOneNameAreNumbered() async {
        let model = WhereToWatchModel(service: Service(devices: [device("a", "Apple TV (7F2A)", "tvos"), device("b", "Apple TV (91C0)", "tvos"), device("c", "Den", "tvos")]))
        _ = await model.load()
        XCTAssertEqual(model.screens.map(\.name), ["Apple TV 1", "Apple TV 2", "Den"])
    }

    func testNoPanelWithoutATVOrWithoutSiloControl() async {
        let alone = await WhereToWatchModel(service: Service(devices: [device("me", "iPhone", "ios")])).load()
        XCTAssertFalse(alone)
        let elsewhere = await WhereToWatchModel(service: Service(devices: [device("a", "Den", "tvos")], isAvailable: false)).load()
        XCTAssertFalse(elsewhere)
    }

    func testStartingWaitsForTheTV() async {
        let service = Service(devices: [device("tv", "Den", "tvos")], states: [("pending", nil), ("completed", nil)])
        let model = WhereToWatchModel(service: service)
        _ = await model.load()
        let started = await model.start(on: model.screens[0]) { self.title }
        XCTAssertTrue(started)
        XCTAssertNil(model.problem)
        XCTAssertEqual(service.launches, [title])
    }

    /// The TV may be starting even when Silo's answer never arrived.
    func testALostAnswerIsAskedForAgain() async {
        for lost in [0...0, 1...1] {
            let service = Service(devices: [device("tv", "Den", "tvos")], states: [("pending", nil), ("completed", nil)], lost: lost)
            let model = WhereToWatchModel(service: service)
            _ = await model.load()
            let started = await model.start(on: model.screens[0]) { self.title }
            XCTAssertTrue(started)
            XCTAssertNil(model.problem)
            XCTAssertEqual(service.launches, [title], "sent once")
        }
    }

    func testAFailureSaysSoAndCanBeTriedAgain() async {
        for reason in ["failed", "timeout", "stream_limit_reached", "version_unsupported"] {
            let model = WhereToWatchModel(service: Service(devices: [device("tv", "Den", "tvos")], states: [("failed", reason)]))
            _ = await model.load()
            let started = await model.start(on: model.screens[0]) { self.title }
            XCTAssertFalse(started)
            XCTAssertNotNil(model.problem, reason)
            XCTAssertNil(model.startingID)
        }
        XCTAssertNotNil(WhereToWatchModel.message(reason: "stream_limit_reached", screen: "Den"))
        XCTAssertNil(WhereToWatchModel.message(reason: "timeout", screen: "Den"))
    }

    /// A profile switch or a closed panel ends a start that wasn't sent.
    func testNothingIsSentOnceThePanelHasClosed() async {
        let service = Service(devices: [device("tv", "Den", "tvos")], states: [("completed", nil)])
        let model = WhereToWatchModel(service: service)
        _ = await model.load()
        let start = Task { @MainActor in
            await model.start(on: model.screens[0]) {
                try? await Task.sleep(for: .seconds(30))
                return self.title
            }
        }
        await Task.yield()
        start.cancel()
        let started = await start.value
        XCTAssertFalse(started)
        XCTAssertEqual(service.launches, [])
        XCTAssertNil(model.problem)
        XCTAssertNil(model.startingID)
    }

    /// The panel's own sign-in is ended even when the first try fails.
    func testThePanelsSignInIsKeptUntilSiloEndsIt() async {
        XCTAssertEqual(SiloRemoteLeftovers.all(), [])
        SiloRemoteLeftovers.add(serverURL: "https://silo.example.com", accessToken: "panel")
        // The clean-up after launch, or another panel closing, leaves it be.
        await SiloRemoteLeftovers.signOut(pause: .zero) { _ in XCTFail("An open panel uses it"); return true }
        SiloRemoteLeftovers.release(accessToken: "panel")
        await SiloRemoteLeftovers.signOut(pause: .zero) { _ in false }
        XCTAssertEqual(SiloRemoteLeftovers.all().map(\.accessToken), ["panel"], "for the next launch")
        await SiloRemoteLeftovers.signOut(pause: .zero) { $0.accessToken == "panel" }
        XCTAssertEqual(SiloRemoteLeftovers.all(), [])
    }

    // MARK: Fixture

    private let title = SiloRemote.Launch(contentId: "movie", fileId: 7, position: 0)

    private func device(_ id: String, _ name: String, _ platform: String, playing: String? = nil) -> SiloRemote.Device {
        .init(id: id, name: name, platform: platform, sessionId: playing.map { _ in "session" }, contentId: playing)
    }

    private final class Service: SiloRemoteService, @unchecked Sendable {
        private let devices: [SiloRemote.Device]
        private let available: Bool
        private var states: [(status: String, reason: String?)]
        private var operation: String?
        /// Which answers after the launch are lost, counting its own as 0.
        private let lost: ClosedRange<Int>?
        private var answered = 0
        private(set) var launches: [SiloRemote.Launch] = []

        init(devices: [SiloRemote.Device], isAvailable: Bool = true, states: [(status: String, reason: String?)] = [],
             lost: ClosedRange<Int>? = nil) {
            self.lost = lost
            self.devices = devices
            available = isAvailable
            self.states = states
        }

        func isAvailable() async throws -> Bool { available }

        func sync(playing: SiloRemote.Playing?, revision: Int64?) async throws -> SiloRemote.Snapshot? { try answer() }

        func launch(_ title: SiloRemote.Launch, on deviceID: String, id: UUID) async throws -> SiloRemote.Snapshot? {
            launches.append(title)
            operation = id.uuidString.lowercased()
            return try answer()
        }

        private func answer() throws -> SiloRemote.Snapshot {
            guard operation != nil else { return snapshot() }
            defer { answered += 1 }
            if lost?.contains(answered) == true { throw HTTPError.network(underlying: URLError(.networkConnectionLost)) }
            return snapshot()
        }

        func respond(_ response: SiloRemote.Response) async throws {}

        private func snapshot() -> SiloRemote.Snapshot {
            var operations: [SiloRemote.Operation] = []
            if let operation, !states.isEmpty {
                let state = states.removeFirst()
                operations = [.init(id: operation, status: state.status, reason: state.reason)]
            }
            return .init(selfId: "me", revision: 1, serverMs: 0, devices: devices, commands: [], operations: operations)
        }
    }
}
