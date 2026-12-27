import XCTest
#if os(tvOS)
@testable import VividTV

/// A phone starting a title on this Apple TV through Silo.
@MainActor
final class PlayOnReceiverTests: XCTestCase {
    func testAFreeTVAcceptsAndPlaysATitle() async {
        let service = Service([
            .list([command("1", "offer", operation: "launch")]),
            .list([command("2", "start", operation: "launch")]),
        ])
        var started: [String] = []
        let playing = SiloRemote.Playing(sessionId: "session", contentId: "movie", position: 12, isPaused: false)
        await run(service, screen(start: { command, _ in started.append(command.id); return playing }))
        XCTAssertEqual(started, ["2"])
        XCTAssertEqual(service.responses, [
            .init(commandId: "1", result: .ready),
            .init(commandId: "2", result: .started, sessionId: "session", position: 12),
        ])
    }

    /// Whoever is watching is never interrupted.
    func testABusyTVRefuses() async {
        let service = Service([
            .list([command("1", "offer", operation: "launch")]), .list([command("2", "start", operation: "launch")]),
        ])
        await run(service, screen(isFree: false, start: { _, _ in XCTFail("Something else is playing"); return nil }))
        XCTAssertEqual(service.responses.map(\.result), [.failed], "and it never accepted the start")
    }

    /// Moving a video here or playing it on several screens isn't offered.
    func testOnlyATitleOfItsOwnIsAccepted() async {
        let service = Service([.list([command("1", "offer", operation: "add")]), .list([command("2", "offer", operation: "move")])])
        await run(service, screen())
        XCTAssertEqual(service.responses.map(\.result), [.failed, .failed])
    }

    /// Silo sends a command until it has the answer. A lost answer goes
    /// again, and the title starts once.
    func testALostAnswerGoesAgain() async {
        let offer = command("0", "offer", operation: "launch"), start = command("1", "start", operation: "launch")
        let service = Service([.list([offer]), .list([start]), .list([start]), .list([])], failures: [nil, URLError(.timedOut)])
        var starts = 0
        let playing = SiloRemote.Playing(sessionId: "session", contentId: "movie", position: 0, isPaused: false)
        await run(service, screen(start: { _, _ in starts += 1; return playing }))
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(service.responses.map(\.result), [.ready, .started, .started])
    }

    /// The server can end the session before the answer arrives.
    func testAStartSiloNoLongerHasIsReportedAsFailed() async {
        let offer = command("0", "offer", operation: "launch"), start = command("1", "start", operation: "launch")
        let service = Service([.list([offer]), .list([start]), .list([start])], failures: [nil, HTTPError.http(statusCode: 409, body: nil)])
        let playing = SiloRemote.Playing(sessionId: "session", contentId: "movie", position: 0, isPaused: false)
        await run(service, screen(start: { _, _ in playing }))
        XCTAssertEqual(service.responses.map(\.result), [.ready, .started, .failed])
    }

    /// iCloud can give two Apple TVs one sign-in, and Silo then sends each
    /// command to both. Only one of them may answer.
    func testOnlyOneOfTwoTVsWithOneSignInAnswers() async {
        let offer = command("1", "offer", operation: "launch")
        // The other one's name shows in a reply that waited.
        for (other, answers) in [("Bedroom", 0), ("Office", 0)] {
            let service = Service([.list([offer])], listedAs: other)
            await run(service, screen(name: "Living Room"))
            XCTAssertEqual(service.responses.count, answers, other)
        }
        // Replies that never wait can be the other one reporting.
        let busy = Service(Array(repeating: .list([offer]), count: 8), waits: false, changes: true)
        await run(busy, screen())
        XCTAssertEqual(busy.responses, [])
        // A start the other one accepted isn't this one's.
        let start = Service([.list([command("2", "start", operation: "launch")])])
        await run(start, screen(start: { _, _ in XCTFail("It wasn't accepted here"); return nil }))
        XCTAssertEqual(start.responses, [])
    }

    /// Picked just after Vivid opened here: no reply waits while the offer is
    /// open, and it's still answered in time.
    func testAnOfferRightAfterOpeningIsAnswered() async {
        let offer = command("1", "offer", operation: "launch")
        let service = Service(Array(repeating: .list([offer]), count: 12), waits: false)
        await run(service, screen())
        XCTAssertEqual(Set(service.responses.map(\.result)), [.ready])
    }

    /// A refusal can pass, such as while the server restarts.
    func testARefusalIsNotForGood() async {
        let service = Service([.list([]), .status(404), .list([command("1", "offer", operation: "launch")])])
        await run(service, screen())
        XCTAssertEqual(service.responses.map(\.result), [.ready])
    }

    /// Vivid can leave the front for a moment before an answer arrives.
    func testAnAnswerOutlivesAMomentAway() async {
        let offer = command("1", "offer", operation: "launch")
        let start = command("2", "start", operation: "launch")
        let service = Service([.list([offer]), .list([start])], failures: [nil, URLError(.networkConnectionLost)])
        let playing = SiloRemote.Playing(sessionId: "session", contentId: "movie", position: 0, isPaused: false)
        let receiver = PlayOnReceiver(service: service)
        await receiver.run(screen: screen(start: { _, _ in playing }), startsAfter: .zero, pace: pace)
        service.add([.list([start])])
        await receiver.run(screen: screen(isFree: false), startsAfter: .zero, pace: pace)
        XCTAssertEqual(service.responses.map(\.result), [.ready, .started, .started])
    }

    func testAnExpiredCommandIsLeft() async {
        let late = SiloRemote.Command(id: "1", action: "pause", sessionId: "session", expiresAtMs: 0)
        let service = Service([.list([late])])
        await run(service, screen(control: { _ in XCTFail("Too late"); return true }))
        XCTAssertEqual(service.responses, [])
    }

    func testControlsAndStopNeedTheSessionPlaying() async {
        let service = Service([.list([
            command("1", "pause", session: "session"), command("2", "stop", session: "session"), command("3", "stop", session: "old"),
        ])])
        await run(service, screen(stop: { $0 == "session" }, control: { $0.sessionId == "session" }))
        XCTAssertEqual(Set(service.responses.map { "\($0.commandId) \($0.result.rawValue)" }), ["1 applied", "2 ended", "3 failed"])
    }

    func testAServerWithoutItIsAskedOnce() async {
        let service = Service([], isAvailable: false)
        await run(service, screen())
        XCTAssertEqual(service.syncs, 0)
    }

    /// Silo can't list an extra. The TV stays on the list without it.
    func testPlaybackSiloCannotListIsLeftOut() async {
        let service = Service([.status(409), .list([]), .list([])])
        let extra = SiloRemote.Playing(sessionId: "extra", contentId: "extra", position: 0, isPaused: false)
        await run(service, screen(playing: { extra }))
        XCTAssertEqual(service.reported, [extra, nil, nil])
    }

    func testARoomIsNamedFromItsNetworkName() {
        XCTAssertEqual(PlayOnDevice.roomName(networkName: "Living-Room.local"), "Living Room")
        XCTAssertNil(PlayOnDevice.roomName(networkName: "localhost"))
        XCTAssertNil(PlayOnDevice.roomName(networkName: ""))
        XCTAssertNil(PlayOnDevice.roomName(networkName: "192.168.1.5"))
        XCTAssertNil(PlayOnDevice.roomName(networkName: "Apple-TV.local"), "every new one is called that")
        let coded = PlayOnDevice.coded(name: "Apple TV", id: "0a1b-7f2a")
        XCTAssertEqual(coded, "Apple TV (7F2A)")
        XCTAssertEqual(PlayOnDevice.plain(coded), "Apple TV")
        XCTAssertEqual(PlayOnDevice.plain("Apple TV 4K (4th generation)"), "Apple TV 4K (4th generation)")
    }

    func testAReservedStartIsUsedOnceAndOnlyByItsFile() throws {
        let reserved = SiloReservedStart()
        XCTAssertNil(try reserved.take(contentID: "movie", fileID: 7))
        reserved.reserve(attemptID: "attempt", contentID: "movie", fileID: 7)
        XCTAssertEqual(try reserved.take(contentID: "movie", fileID: 7), "attempt")
        XCTAssertNil(try reserved.take(contentID: "movie", fileID: 7))
        reserved.reserve(attemptID: "attempt", contentID: "movie", fileID: 7)
        XCTAssertNil(try reserved.take(contentID: "other", fileID: 9))
        XCTAssertNil(try reserved.take(contentID: "movie", fileID: 7), "something else was played")
        reserved.reserve(attemptID: "attempt", contentID: "movie", fileID: 7)
        XCTAssertThrowsError(try reserved.take(contentID: "movie", fileID: 8), "the file asked for is gone")
    }

    // MARK: Fixture

    private let pace = PlayOnReceiver.Pace(
        gap: .milliseconds(20), waited: .milliseconds(40), quiet: .milliseconds(60), retry: .milliseconds(20), refused: .milliseconds(20),
        standDown: .milliseconds(20))

    private func run(_ service: Service, _ screen: PlayOnReceiver.Screen) async {
        await PlayOnReceiver(service: service).run(screen: screen, startsAfter: .zero, pace: pace)
    }

    private func screen(
        name: String = "Den",
        isFree: Bool = true,
        playing: @escaping @MainActor @Sendable () -> SiloRemote.Playing? = { nil },
        start: @escaping @MainActor @Sendable (SiloRemote.Command, Duration) async -> SiloRemote.Playing? = { _, _ in nil },
        stop: @escaping @MainActor @Sendable (String) async -> Bool = { _ in false },
        control: @escaping @MainActor @Sendable (SiloRemote.Command) -> Bool = { _ in false }
    ) -> PlayOnReceiver.Screen {
        .init(name: name, isFree: { isFree }, playing: playing, start: start, stop: stop, control: control)
    }

    private func command(_ id: String, _ action: String, operation: String? = nil, session: String? = nil) -> SiloRemote.Command {
        SiloRemote.Command(id: id, action: action, operationId: "operation", operationAction: operation, sessionId: session, expiresAtMs: 8_000)
    }

    /// Answers each report in turn, then says the account has left.
    private final class Service: SiloRemoteService, @unchecked Sendable {
        enum Answer { case list([SiloRemote.Command]), status(Int) }

        private let lock = NSLock()
        private var answers: [Answer]
        private let available: Bool
        private let listedAs: String
        private var failures: [Error?]
        private let waits: Bool
        /// Another Apple TV with this sign-in reports between replies.
        private let changes: Bool
        private var serverRevision: Int64 = 1
        private(set) var responses: [SiloRemote.Response] = []
        private(set) var reported: [SiloRemote.Playing?] = []
        var syncs: Int { reported.count }

        init(_ answers: [Answer], isAvailable: Bool = true, listedAs: String = "Den", failures: [Error?] = [], waits: Bool = true, changes: Bool = false) {
            self.answers = answers
            self.listedAs = listedAs
            self.failures = failures
            self.waits = waits
            self.changes = changes
            available = isAvailable
        }

        func add(_ more: [Answer]) { lock.withLock { answers += more } }

        func isAvailable() async throws -> Bool { available }

        func sync(playing: SiloRemote.Playing?, revision: Int64?) async throws -> SiloRemote.Snapshot? {
            let answer = lock.withLock { () -> Answer? in
                guard !answers.isEmpty else { return nil }
                reported.append(playing)
                if changes { serverRevision += 1 }
                return answers.removeFirst()
            }
            // As Silo does until something changes.
            if waits { try await Task.sleep(for: .milliseconds(60)) }
            switch answer {
            case .list(let commands):
                return .init(selfId: "tv", revision: lock.withLock { serverRevision }, serverMs: 0, devices: [.init(id: "tv", name: listedAs, platform: "tvos")], commands: commands, operations: [])
            case .status(let status):
                throw HTTPError.http(statusCode: status, body: nil)
            case nil:
                return nil
            }
        }

        func launch(_ title: SiloRemote.Launch, on deviceID: String, id: UUID) async throws -> SiloRemote.Snapshot? { nil }

        func respond(_ response: SiloRemote.Response) async throws {
            let failure: Error? = lock.withLock {
                responses.append(response)
                return failures.isEmpty ? nil : failures.removeFirst()
            }
            if let failure { throw failure }
        }
    }
}
#endif
