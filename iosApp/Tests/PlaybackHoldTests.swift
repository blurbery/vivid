// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import AVFoundation
import Foundation
import UIKit
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What the hold tests share: a silent file to play, a window for the
/// engine, and the audio session's notifications.
@MainActor
enum PlaybackHoldFixture {
    /// A Matroska file of silent PCM, written to the temporary folder. The
    /// caller removes it.
    static func audioFile(seconds: Int) throws -> URL {
        func integer(_ value: UInt64, width: Int? = nil) -> Data {
            let count = width ?? max(1, (64 - value.leadingZeroBitCount + 7) / 8)
            return Data((0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        func element(_ id: UInt64, _ data: Data) -> Data {
            var count = 1
            while UInt64(data.count) >= (UInt64(1) << (count * 7)) - 1 { count += 1 }
            return integer(id) + integer(UInt64(data.count) | (UInt64(1) << (count * 7)), width: count) + data
        }
        func number(_ id: UInt64, _ value: UInt64) -> Data { element(id, integer(value)) }
        let header = number(0x4286, 1) + number(0x42F7, 1) + number(0x42F2, 4) + number(0x42F3, 8)
            + element(0x4282, Data("matroska".utf8)) + number(0x4287, 4) + number(0x4285, 2)
        let info = number(0x2AD7B1, 1_000_000)
            + element(0x4489, integer(Double(seconds * 1000).bitPattern, width: 8))
        let audio = number(0xD7, 1) + number(0x73C5, 1) + number(0x83, 2)
            + element(0x86, Data("A_PCM/INT/LIT".utf8))
            + element(0xE1, element(0xB5, integer(Double(48000).bitPattern, width: 8))
                + number(0x9F, 1) + number(0x6264, 16))
        var segment = element(0x1549A966, info) + element(0x1654AE6B, element(0xAE, audio))
        // A tenth of a second of 48 kHz, 16-bit mono silence in each cluster.
        for index in 0..<(seconds * 10) {
            segment += element(0x1F43B675, number(0xE7, UInt64(index * 100))
                + element(0xA3, Data([0x81, 0, 0, 0x80]) + Data(repeating: 0, count: 9600)))
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mkv")
        try (element(0x1A45DFA3, header) + element(0x18538067, segment)).write(to: url)
        return url
    }

    /// A window holding the engine's surface. The caller hides it.
    static func window(for engine: VividEngine) -> UIWindow {
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        }
        let host = UIViewController()
        window.rootViewController = host
        host.view.addSubview(engine.surface)
        engine.surface.frame = host.view.bounds
        engine.surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        return window
    }

    static func interruption(_ type: AVAudioSession.InterruptionType, shouldResume: Bool = false) -> Notification {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if shouldResume {
            info[AVAudioSessionInterruptionOptionKey] = AVAudioSession.InterruptionOptions.shouldResume.rawValue
        }
        return Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: info)
    }

    #if os(iOS)
    /// An interruption's reason is only read on iPhone and iPad.
    static func interruption(
        _ type: AVAudioSession.InterruptionType, reason: AVAudioSession.InterruptionReason
    ) -> Notification {
        Notification(name: AVAudioSession.interruptionNotification, object: nil, userInfo: [
            AVAudioSessionInterruptionTypeKey: type.rawValue,
            AVAudioSessionInterruptionReasonKey: reason.rawValue,
        ])
    }
    #endif
}

/// The app's one playback hold: what begins it, what may play through it,
/// and that every controller, the Picture in Picture window and an AirPlay
/// receiver answer to the same one.
@MainActor
final class PlaybackHoldTests: XCTestCase {
    private var hold: VividPlaybackHold { .shared }
    /// What a test made, put away when it ends.
    private var controllers: [VividPlaybackController] = []
    private var windows: [UIWindow] = []
    private var files: [URL] = []
    #if os(iOS)
    private var receivers: [AirPlayVideoHandOff] = []
    #endif

    /// Counts on the main actor, for closures that are called from it.
    @MainActor
    private final class Counter {
        var value = 0
    }

    // The hold is the app's, so one a test left behind would hold every
    // test after it.
    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        #if os(iOS)
        receivers.forEach { $0.stop() }
        receivers.removeAll()
        #endif
        controllers.forEach { $0.stop() }
        controllers.removeAll()
        for window in windows {
            window.isHidden = true
            window.rootViewController = nil
        }
        windows.removeAll()
        files.forEach { try? FileManager.default.removeItem(at: $0) }
        files.removeAll()
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    /// Counts the holds that begin until the test ends.
    private func countHoldsBegun() -> Counter {
        let counter = Counter()
        let observer = NotificationCenter.default.addObserver(
            forName: VividPlaybackHold.holdBeganNotification, object: nil, queue: nil
        ) { _ in MainActor.assumeIsolated { counter.value += 1 } }
        addTeardownBlock { NotificationCenter.default.removeObserver(observer) }
        return counter
    }

    /// A silent file, removed when the test ends.
    private func audioFile() throws -> URL {
        let file = try PlaybackHoldFixture.audioFile(seconds: 30)
        files.append(file)
        return file
    }

    /// A muted controller on a window, stopped when the test ends. It never
    /// reaches the real audio session.
    private func makeController() throws -> VividPlaybackController {
        let controller = try VividPlaybackController()
        controllers.append(controller)
        windows.append(PlaybackHoldFixture.window(for: controller.engine))
        controller.activateAudioSession = { true }
        controller.setMuted(true)
        return controller
    }

    // MARK: Fixtures

    private func wait(
        _ what: String, seconds: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line,
        until condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition(), what, file: file, line: line)
    }

    /// Long enough for a Play that shouldn't happen to have shown.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(400))
    }

    /// The engine hasn't started, and comes to rest paused.
    private func assertStaysPaused(
        _ controller: VividPlaybackController, _ message: String = "",
        file: StaticString = #filePath, line: UInt = #line
    ) async throws {
        try await settle()
        XCTAssertNotEqual(controller.engine.state, .playing, message, file: file, line: line)
        try await wait("Comes to rest paused. \(message)", file: file, line: line) {
            controller.engine.state == .paused
        }
    }

    /// A controller with a real, audio-only load, playing or paused.
    private func loadedController(playing: Bool = true) async throws -> VividPlaybackController {
        let controller = try makeController()
        let epoch = controller.beginLoad(
            try VividLoadSpec(offlineURL: try audioFile(), startPosition: 0, audioOnly: true),
            shouldPlayWhenReady: playing)
        try await controller.finishLoad(epoch)
        if playing {
            controller.play()
            try await wait("The load plays") { controller.engine.state == .playing }
        } else {
            controller.pause()
            try await wait("The load is paused") { controller.engine.state == .paused }
        }
        return controller
    }

    private func spec() throws -> VividLoadSpec {
        try VividLoadSpec(directURL: try XCTUnwrap(URL(string: "https://example.invalid/video.mp4")),
                          headers: [:], startPosition: 0, audioOnly: false)
    }

    // MARK: The hold

    func testAHoldBeginsOnceAndEveryAdditionCounts() {
        let began = countHoldsBegun()
        let start = hold.generation
        XCTAssertFalse(hold.isHeld)

        hold.interruptionBegan()
        XCTAssertTrue(hold.isHeld)
        XCTAssertEqual(hold.generation, start + 1)
        XCTAssertEqual(began.value, 1, "Posted as the hold begins")

        // Playback paused for it, then the headphones went: the same hold.
        hold.holdUntilPlay()
        hold.holdUntilPlay()
        XCTAssertEqual(began.value, 1, "A hold already in place doesn't begin again")
        XCTAssertEqual(hold.generation, start + 3, "Each addition still counts")

        hold.interruptionEnded()
        XCTAssertTrue(hold.isHeld, "A hold that paused playback outlasts the interruption")
        hold.end()
        XCTAssertFalse(hold.isHeld)
        XCTAssertEqual(hold.generation, start + 3, "Ending a hold doesn't count")

        hold.holdUntilPlay()
        XCTAssertEqual(began.value, 2, "The next hold begins")
        XCTAssertEqual(hold.generation, start + 4)
    }

    func testAnInterruptionOverNothingPausedHoldsOnlyUntilItEnds() {
        hold.interruptionBegan()
        XCTAssertTrue(hold.isHeld)
        hold.interruptionEnded()
        XCTAssertFalse(hold.isHeld)
    }

    func testOnlyAViewerActionAfterTheHoldBeganMayPlay() {
        let before = hold.viewerStamp()
        XCTAssertTrue(hold.permitsPlay(.automatic))
        XCTAssertTrue(hold.permitsPlay(.viewer(before)))

        hold.holdUntilPlay()
        XCTAssertFalse(hold.permitsPlay(.automatic))
        XCTAssertFalse(hold.permitsPlay(.viewer(before)), "Asked for before the hold, delivered during it")
        let during = hold.viewerStamp()
        XCTAssertTrue(hold.permitsPlay(.viewer(during)), "Asked for after the hold began")

        // A second call, or headphones going, after the viewer asked.
        hold.interruptionBegan()
        XCTAssertFalse(hold.permitsPlay(.viewer(during)), "The hold was added to after the viewer asked")
        XCTAssertTrue(hold.permitsPlay(.viewer(hold.viewerStamp())))

        hold.end()
        XCTAssertTrue(hold.permitsPlay(.automatic))
        // A hold that has ended still stands between an earlier press and
        // its delivery: only a press made since it was last added to plays.
        XCTAssertFalse(hold.permitsPlay(.viewer(before)), "Asked for before a hold that has since ended")
        XCTAssertFalse(hold.permitsPlay(.viewer(during)), "Asked for before the hold was added to")
        XCTAssertTrue(hold.permitsPlay(.viewer(hold.viewerStamp())))
    }

    /// A call that comes and goes over a paused player or a title still
    /// loading ends by itself. A press from before it, delivered after it,
    /// still doesn't start playback; one made during it or after it does.
    func testAPressFromBeforeAHoldThatEndedByItselfDoesNotPlay() {
        let before = hold.viewerStamp()
        hold.interruptionBegan()
        let during = hold.viewerStamp()
        hold.interruptionEnded()
        XCTAssertFalse(hold.isHeld)
        XCTAssertTrue(hold.permitsPlay(.automatic))
        XCTAssertFalse(hold.permitsPlay(.viewer(before)))
        XCTAssertFalse(hold.acceptViewerStart(.viewer(before)))
        XCTAssertTrue(hold.permitsPlay(.viewer(during)), "Pressed during the call, with nothing added since")
        XCTAssertTrue(hold.acceptViewerStart(.viewer(hold.viewerStamp())))
    }

    // MARK: play(origin:)

    func testAnAutomaticPlayIsRefusedWhileHeldAndChangesNothing() async throws {
        let controller = try await loadedController()
        let before = hold.viewerStamp()
        controller.audioSessionChanged(.interruptionBegan)
        try await wait("The interruption pauses") { controller.engine.state == .paused }
        XCTAssertFalse(controller.permitsAutomaticPlay)

        XCTAssertFalse(controller.play(origin: .automatic))
        XCTAssertFalse(controller.play(origin: .viewer(before)), "The viewer asked before the hold began")
        XCTAssertFalse(controller.shouldPlayWhenReady, "A refused Play leaves the play intent alone")
        XCTAssertTrue(controller.isLocallyHeld)
        try await assertStaysPaused(controller)

        XCTAssertTrue(controller.play(origin: .viewer(hold.viewerStamp())))
        XCTAssertFalse(controller.isLocallyHeld, "The viewer's own Play ends the hold")
        XCTAssertTrue(controller.permitsAutomaticPlay)
        try await wait("It plays") { controller.engine.state == .playing }
    }

    func testAnAutomaticPlayPlaysWithNoHold() async throws {
        let controller = try await loadedController(playing: false)
        XCTAssertTrue(controller.permitsAutomaticPlay)
        XCTAssertTrue(controller.play(origin: .automatic))
        XCTAssertTrue(controller.shouldPlayWhenReady)
        try await wait("It plays, as before") { controller.engine.state == .playing }
        XCTAssertFalse(controller.isLocallyHeld)
    }

    // MARK: beginLoad(origin:)

    func testALoadBegunWhileHeldOpensPausedUnlessTheViewerAskedForIt() throws {
        let controller = try makeController()
        let before = hold.viewerStamp()
        hold.holdUntilPlay()

        _ = controller.beginLoad(try spec())
        XCTAssertFalse(controller.shouldPlayWhenReady, "An automatic load doesn't play through a hold")
        XCTAssertTrue(controller.isLocallyHeld)

        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: true, origin: .viewer(before))
        XCTAssertFalse(controller.shouldPlayWhenReady, "Nor does a title the viewer asked for before the hold")
        XCTAssertTrue(controller.isLocallyHeld)

        // The viewer changing something on a paused title isn't a Play.
        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: false, origin: .viewer(hold.viewerStamp()))
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertTrue(controller.isLocallyHeld, "A load that stays paused leaves the hold in place")

        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: true, origin: .viewer(hold.viewerStamp()))
        XCTAssertTrue(controller.shouldPlayWhenReady, "A title the viewer starts during the hold plays")
        XCTAssertFalse(controller.isLocallyHeld, "And ends the hold, like their Play")
    }

    func testALoadBegunWithNoHoldKeepsItsPlayIntent() throws {
        let controller = try makeController()
        _ = controller.beginLoad(try spec())
        XCTAssertTrue(controller.shouldPlayWhenReady, "As before: a load plays when ready by default")
        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: false, origin: .viewer(hold.viewerStamp()))
        XCTAssertFalse(controller.shouldPlayWhenReady)
        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: true, origin: .automatic)
        XCTAssertTrue(controller.shouldPlayWhenReady)
    }

    func testAnAutomaticLoadThatOpensDuringAHoldStaysPausedUntilPlay() async throws {
        let controller = try await loadedController()
        controller.audioSessionChanged(.personalOutputLost)
        try await wait("Losing the headphones pauses") { controller.engine.state == .paused }

        // The next episode, a recovery reload or a group's title.
        let epoch = controller.beginLoad(
            try VividLoadSpec(offlineURL: try audioFile(), startPosition: 0, audioOnly: true))
        try await controller.finishLoad(epoch)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        // What the player does once a load has opened.
        XCTAssertFalse(controller.play(origin: .automatic))
        try await assertStaysPaused(controller, "Nothing plays on the speaker")
        XCTAssertTrue(controller.isLocallyHeld)

        controller.play()
        try await wait("The viewer's Play starts it") { controller.engine.state == .playing }
    }

    // MARK: Interruptions kept apart (a route that went away, and a call)

    /// A clock for the hold that only the test moves.
    private func holdClock() -> Counter {
        let clock = Counter()
        clock.value = 1_000
        hold.uptime = { TimeInterval(clock.value) }
        return clock
    }

    /// An end is the end of whichever interruption began last.
    func testTheEndOfARouteDisconnectedInterruptionDoesNotEndACallsHold() async throws {
        let controller = try await loadedController(playing: false)
        let clock = holdClock()
        // Headphones go away during a call.
        controller.audioSessionChanged(.interruptionBegan)
        clock.value += 1
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        XCTAssertTrue(controller.isLocallyHeld)

        // iOS ends the route's interruption straight away; the call goes on.
        clock.value += 1
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "The call still has the session")
        XCTAssertFalse(hold.awaitsLostRouteInterruptionEnd)
        XCTAssertFalse(controller.play(origin: .automatic))

        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The call's own end ends its hold")
        try await assertStaysPaused(controller)
    }

    /// The end of a route-disconnected interruption often never arrives. A
    /// call that begins and ends just after one still gets its own end.
    func testAShortCallAfterARouteDisconnectedInterruptionGetsItsOwnEnd() async throws {
        let controller = try await loadedController(playing: false)
        let clock = holdClock()
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        XCTAssertFalse(controller.isLocallyHeld)

        // Well inside the route's window.
        clock.value += 1
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)
        clock.value += 2
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The call began last, so the end is the call's")
        XCTAssertTrue(controller.permitsAutomaticPlay)
        XCTAssertTrue(hold.awaitsLostRouteInterruptionEnd, "The route's interruption still waits for its own")

        // A second short call, still inside the window, is the same.
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)
        clock.value += 1
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld)

        // The route's end, if it does arrive, changes nothing.
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld)
        XCTAssertFalse(hold.awaitsLostRouteInterruptionEnd)
        try await assertStaysPaused(controller)
    }

    /// With the route's interruption between two calls' (an alarm during a
    /// call that lost its headphones, say), each end goes to the latest.
    func testEndsArePairedWithTheLatestInterruptionInTurn() async throws {
        let controller = try await loadedController(playing: false)
        _ = holdClock()
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        XCTAssertTrue(controller.isLocallyHeld)

        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "The second route's end isn't the call's")
        XCTAssertTrue(hold.awaitsLostRouteInterruptionEnd, "The first route's interruption still waits")
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The call's end")
        XCTAssertTrue(hold.awaitsLostRouteInterruptionEnd)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.awaitsLostRouteInterruptionEnd, "The first route's end")
        XCTAssertFalse(controller.isLocallyHeld)
    }

    /// A hand-off accepted before its player exists: a call while the other
    /// device answers holds the player to come, so it opens paused.
    func testACallWhileAnAcceptedHandOffIsOnItsWayHoldsIt() {
        let accepted = hold.viewerStamp()
        let awaited = hold.awaitPlayer()
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.isHeld)
        XCTAssertFalse(hold.permitsPlay(.viewer(accepted)), "Accepted before the call began")
        hold.stopAwaitingPlayer(awaited)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld)
    }

    func testTheViewersStartEndsAHoldAtThePressAndNothingElseDoes() {
        let before = hold.viewerStamp()
        hold.holdUntilPlay()
        XCTAssertFalse(hold.acceptViewerStart(.automatic))
        XCTAssertFalse(hold.acceptViewerStart(.viewer(before)), "Asked for before the hold began")
        XCTAssertTrue(hold.isHeld, "Neither ends it")

        XCTAssertTrue(hold.acceptViewerStart(.viewer(hold.viewerStamp())))
        XCTAssertFalse(hold.isHeld, "The viewer's press ends it")
        XCTAssertTrue(hold.acceptViewerStart(.automatic), "With no hold anything may start")
    }

    /// A call, a route-disconnected interruption during it, then an alarm:
    /// the alarm's end leaves the call's interruption in place.
    func testAnAlarmDuringACallEndsWithTheCallStillOn() async throws {
        let controller = try await loadedController(playing: false)
        _ = holdClock()
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)

        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "The alarm ended; the call is still on")
        XCTAssertFalse(controller.permitsAutomaticPlay)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "The route's end")
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The call's end")
    }

    /// A route-disconnected interruption stops waiting for its end by
    /// itself, with nothing arriving to tell it to.
    func testARouteDisconnectedInterruptionStopsWaitingByItself() async throws {
        let controller = try await loadedController(playing: false)
        let clock = holdClock()
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        XCTAssertTrue(hold.awaitsLostRouteInterruptionEnd)

        clock.value += Int(VividPlaybackHold.lostRouteInterruptionWindow)
        XCTAssertTrue(hold.awaitsLostRouteInterruptionEnd, "Still inside the window")
        XCTAssertTrue(controller.isLocallyHeld)

        clock.value += 1
        XCTAssertFalse(hold.awaitsLostRouteInterruptionEnd, "No event, only time")
        XCTAssertTrue(controller.isLocallyHeld, "The call's hold is the call's, whatever the route's did")

        // The only end that arrives is then the call's.
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The route's interruption no longer takes the call's end")
    }

    func testARouteDisconnectedInterruptionAloneTakesItsOwnEnd() async throws {
        let controller = try await loadedController(playing: false)
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld)

        // The next call isn't short of an end because of it.
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld)
    }

    func testARouteDisconnectedInterruptionThatNeverEndedDoesNotTakeALaterCallsEnd() async throws {
        let controller = try await loadedController(playing: false)
        var now: TimeInterval = 1_000
        hold.uptime = { now }
        // No end is promised for an interruption.
        controller.audioSessionChanged(.interruptionBeganForLostRoute)

        now += VividPlaybackHold.lostRouteInterruptionWindow + 60
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(controller.isLocallyHeld)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The call's end isn't taken for the route's, long after it")
    }

    // MARK: A hold already in place takes whatever comes next

    /// The viewer starts another title during a hold, and a call begins
    /// while that title is still being prepared: the old load is retired by
    /// then and the new one hasn't begun, so no controller has anything
    /// committed.
    func testAHoldInPlaceTakesACallThatBeginsWhileNothingIsCommitted() async throws {
        let controller = try await loadedController()
        controller.audioSessionChanged(.interruptionBegan)
        try await wait("The interruption pauses") { controller.engine.state == .paused }
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(hold.heldUntilPlay)

        // Play Now, stamped as it is pressed. The player retires the load.
        let pressed = hold.viewerStamp()
        XCTAssertTrue(hold.permitsPlay(.viewer(pressed)))
        controller.stop()
        XCTAssertFalse(controller.hasCommittedActiveLoad)
        let began = countHoldsBegun()
        let generation = hold.generation

        // As the system posts it.
        NotificationCenter.default.post(PlaybackHoldFixture.interruption(.began))
        try await wait("The hold takes the call") { self.hold.audioInterrupted }
        XCTAssertGreaterThan(hold.generation, generation, "The hold was added to")
        XCTAssertEqual(began.value, 0, "The same hold, not a new one")
        XCTAssertTrue(hold.needsAudioSessionActivation)
        XCTAssertFalse(hold.permitsPlay(.viewer(pressed)), "Pressed before the call began")

        // The title the viewer asked for opens during the call.
        let epoch = controller.beginLoad(
            try VividLoadSpec(offlineURL: try audioFile(), startPosition: 0, audioOnly: true),
            shouldPlayWhenReady: true, origin: .viewer(pressed))
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await controller.finishLoad(epoch)
        XCTAssertFalse(controller.play(origin: .viewer(pressed)))
        try await assertStaysPaused(controller, "Nothing starts under the call")
        XCTAssertTrue(controller.isLocallyHeld)

        NotificationCenter.default.post(PlaybackHoldFixture.interruption(.ended, shouldResume: true))
        try await wait("The call ends") { !self.hold.audioInterrupted }
        XCTAssertTrue(controller.isLocallyHeld, "What was held until Play still is")
        XCTAssertFalse(controller.play(origin: .viewer(pressed)))

        XCTAssertTrue(controller.play(origin: .viewer(hold.viewerStamp())))
        try await wait("The viewer's next Play starts it") { controller.engine.state == .playing }
    }

    /// The same while only a paused player's call holds: the hold lasts as
    /// long as the later call does.
    func testAHoldOverAPausedPlayerTakesALaterCallWhileNothingIsCommitted() async throws {
        let controller = try await loadedController(playing: false)
        controller.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.audioInterrupted)
        XCTAssertFalse(hold.heldUntilPlay)
        let pressed = hold.viewerStamp()
        controller.stop()

        // An alarm during the call.
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertFalse(hold.permitsPlay(.viewer(pressed)))
        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: true, origin: .viewer(pressed))
        XCTAssertFalse(controller.shouldPlayWhenReady)
        XCTAssertTrue(controller.isLocallyHeld)

        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(hold.isHeld, "The alarm's end; the call is still on")
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld, "Nothing was paused for it, so it ends with the call")
    }

    /// A call, then an alarm straight after it: two interruptions, each
    /// with its own end.
    func testACallThenAnAlarmNeedBothEnds() async throws {
        let controller = try await loadedController(playing: false)
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "The alarm ended; the call is still on")
        XCTAssertFalse(controller.permitsAutomaticPlay)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld)
    }

    /// The viewer's Play during a call leaves nothing pending, so a later
    /// call's end is its own.
    func testTheViewersPlayLeavesNoInterruptionPending() async throws {
        let controller = try await loadedController(playing: false)
        controller.audioSessionChanged(.interruptionBegan)
        controller.play()
        XCTAssertFalse(controller.isLocallyHeld)
        controller.pause()
        controller.audioSessionChanged(.interruptionBegan)
        controller.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(controller.isLocallyHeld, "The later call's own end")
    }

    func testAHoldInPlaceTakesLostHeadphonesWhileNothingIsCommitted() throws {
        let controller = try makeController()
        // A call over a player that was paused, which has since been closed.
        hold.interruptionBegan()
        let pressed = hold.viewerStamp()
        XCTAssertFalse(controller.hasCommittedActiveLoad)

        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(hold.heldUntilPlay, "Headphones lost during a hold stay held until Play")
        XCTAssertTrue(hold.needsAudioSessionActivation)
        XCTAssertFalse(hold.permitsPlay(.viewer(pressed)), "Pressed while the headphones were still there")

        _ = controller.beginLoad(try spec(), shouldPlayWhenReady: true, origin: .viewer(pressed))
        XCTAssertFalse(controller.shouldPlayWhenReady)
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertTrue(controller.isLocallyHeld, "The end of the call doesn't put it on the speaker")
    }

    /// A player already held and paused loses its headphones again, with
    /// no interruption and nothing playing.
    func testAFurtherHeadphoneLossAddsToAHoldOverACommittedPlayer() async throws {
        let controller = try await loadedController()
        controller.audioSessionChanged(.personalOutputLost)
        try await wait("Losing the headphones pauses") { controller.engine.state == .paused }
        XCTAssertFalse(hold.audioInterrupted)
        XCTAssertFalse(controller.shouldPlayWhenReady)

        // The viewer connects another pair and asks for Play; that pair
        // goes before the Play is delivered.
        let pressed = hold.viewerStamp()
        let began = countHoldsBegun()
        let generation = hold.generation
        controller.audioSessionChanged(.personalOutputLost)
        XCTAssertGreaterThan(hold.generation, generation, "The hold was added to")
        XCTAssertEqual(began.value, 0, "The same hold, not a new one")
        XCTAssertFalse(hold.permitsPlay(.viewer(pressed)))
        XCTAssertFalse(controller.play(origin: .viewer(pressed)))
        try await assertStaysPaused(controller, "A Play asked for before the loss doesn't start it")
        XCTAssertTrue(controller.isLocallyHeld)

        // A route-disconnected interruption counts the same way.
        let again = hold.viewerStamp()
        controller.audioSessionChanged(.interruptionBeganForLostRoute)
        XCTAssertFalse(hold.permitsPlay(.viewer(again)))

        XCTAssertTrue(controller.play(origin: .viewer(hold.viewerStamp())))
        try await wait("The viewer's next Play starts it") { controller.engine.state == .playing }
    }

    // MARK: One hold for the app

    func testEveryControllerSharesTheHold() async throws {
        let first = try await loadedController()
        let second = try await loadedController()
        XCTAssertFalse(second.isLocallyHeld)

        // Once, through the notification centre, as the system posts it.
        NotificationCenter.default.post(PlaybackHoldFixture.interruption(.began))
        try await wait("The interruption pauses both") {
            first.engine.state == .paused && second.engine.state == .paused
        }
        XCTAssertFalse(first.shouldPlayWhenReady)
        XCTAssertFalse(second.shouldPlayWhenReady)
        XCTAssertTrue(first.isLocallyHeld)
        XCTAssertTrue(second.isLocallyHeld)
        XCTAssertFalse(second.play(origin: .automatic))

        NotificationCenter.default.post(PlaybackHoldFixture.interruption(.ended, shouldResume: true))
        try await settle()
        XCTAssertTrue(first.isLocallyHeld, "The end of the interruption doesn't end the hold")
        XCTAssertTrue(second.isLocallyHeld)

        // The viewer's Play on either ends the one hold.
        second.play()
        XCTAssertFalse(first.isLocallyHeld)
        XCTAssertFalse(second.isLocallyHeld)
        try await wait("The one the viewer played plays") { second.engine.state == .playing }
        try await assertStaysPaused(first, "The other waits for its own Play")
    }

    /// The system's notification is answered once for the app, however many
    /// controllers are alive: one hold begins, and the latest-playback record
    /// counts it once.
    func testAnInterruptionIsAnsweredOnceForTheApp() async throws {
        let first = try await loadedController()
        let second = try await loadedController()
        let began = countHoldsBegun()
        let generation = hold.generation

        NotificationCenter.default.post(PlaybackHoldFixture.interruption(.began))
        try await wait("The interruption pauses both") {
            first.engine.state == .paused && second.engine.state == .paused
        }
        XCTAssertEqual(began.value, 1)
        // The interruption, then the one pause for it.
        XCTAssertEqual(hold.generation, generation + 2)
        if PlaybackSessionRecorder.isEnabled, PlaybackSessionRecorder.shared.isRecording {
            XCTAssertEqual(PlaybackSessionRecorder.shared.latest()?.totals.localHolds, ["interruption": 1])
        }
    }

    func testAControllerMadeDuringAHoldIsHeld() async throws {
        let old = try await loadedController()
        let asked = Counter()
        old.activateAudioSession = { asked.value += 1; return true }
        old.audioSessionChanged(.interruptionBegan)
        try await wait("The interruption pauses") { old.engine.state == .paused }
        old.audioSessionChanged(.interruptionEnded)
        // The player is replaced: its model is closed and another made.
        old.stop()
        XCTAssertTrue(old.isLocallyHeld, "Stopping a player doesn't end the app's hold")

        let replacement = try makeController()
        replacement.activateAudioSession = { asked.value += 1; return true }
        XCTAssertTrue(replacement.isLocallyHeld, "A new controller is held like the one before it")
        XCTAssertFalse(replacement.permitsAutomaticPlay)

        let epoch = replacement.beginLoad(
            try VividLoadSpec(offlineURL: try audioFile(), startPosition: 0, audioOnly: true))
        try await replacement.finishLoad(epoch)
        XCTAssertFalse(replacement.shouldPlayWhenReady)
        XCTAssertFalse(replacement.play(origin: .automatic))
        try await assertStaysPaused(replacement, "The replacement doesn't play through the hold")
        XCTAssertEqual(asked.value, 0)

        replacement.play()
        XCTAssertFalse(replacement.isLocallyHeld)
        try await wait("The viewer's Play starts it") { replacement.engine.state == .playing }
        XCTAssertEqual(asked.value, 1, "The first Play after the hold asks for the session, on the new controller too")
    }

    func testACallOverALoadStillOpeningHoldsItUntilTheCallEnds() throws {
        let controller = try makeController()
        let pressed = hold.viewerStamp()
        _ = controller.beginLoad(try spec(), origin: .viewer(pressed))
        hold.audioSessionChanged(.interruptionBegan)
        XCTAssertTrue(hold.isHeld, "What the load opens waits for the call")
        XCTAssertFalse(hold.permitsPlay(.automatic))
        hold.audioSessionChanged(.interruptionEnded)
        XCTAssertFalse(hold.isHeld)
        XCTAssertFalse(
            hold.permitsPlay(.viewer(pressed)), "The title asked for before the call doesn't start after it by itself")
    }

    func testLostHeadphonesOverALoadStillOpeningHoldItUntilPlay() throws {
        let controller = try makeController()
        let pressed = hold.viewerStamp()
        _ = controller.beginLoad(try spec(), origin: .viewer(pressed))
        XCTAssertTrue(controller.shouldPlayWhenReady, "The load is armed to play")
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertTrue(hold.isHeld, "What the load opens doesn't start on the speaker")
        XCTAssertTrue(hold.heldUntilPlay)
        XCTAssertFalse(hold.permitsPlay(.automatic))
        XCTAssertFalse(hold.permitsPlay(.viewer(pressed)), "Asked for while the headphones were still there")
        XCTAssertFalse(controller.play(origin: .viewer(pressed)))
        // Only the viewer's Play ends it.
        XCTAssertTrue(controller.play(origin: .viewer(hold.viewerStamp())))
        XCTAssertFalse(hold.isHeld)
    }

    func testLostHeadphonesOverAPausedPlayerStillHoldNothing() async throws {
        let controller = try await loadedController(playing: false)
        hold.audioSessionChanged(.personalOutputLost)
        XCTAssertFalse(hold.isHeld, "A title the viewer paused has a committed load and nothing to pause")
        _ = controller
    }

    // MARK: Picture in Picture

    #if os(iOS)
    /// A picture source for an audio-only load: the window's Play and Pause
    /// reach the controller the same way whatever is playing.
    private func pictureSource(of controller: VividPlaybackController) -> SampleBufferPiPSource {
        SampleBufferPiPSource(layer: AVSampleBufferDisplayLayer(), engine: controller.engine)
    }

    func testTheWindowsPauseWinsOverAPlayStillWaiting() async throws {
        let controller = try await loadedController(playing: false)
        let source = pictureSource(of: controller)
        var reported: [PlaybackState] = []
        let reports = controller.engine.$state.sink { reported.append($0) }
        defer { reports.cancel() }

        // Play reaches the engine a turn later; the window's Pause comes first.
        controller.play()
        source.setPlaying(false)
        XCTAssertFalse(controller.shouldPlayWhenReady, "The window's Pause is the last thing asked for")
        try await settle()
        XCTAssertFalse(reported.contains(.playing), "The Play that was waiting never reaches the engine")
        XCTAssertEqual(controller.engine.state, .paused)
    }

    func testTheWindowsPlayAndPauseSetThePlayIntent() async throws {
        let controller = try await loadedController(playing: false)
        let source = pictureSource(of: controller)
        source.setPlaying(true)
        XCTAssertTrue(controller.shouldPlayWhenReady)
        try await wait("The window's Play starts the engine") { controller.engine.state == .playing }
        XCTAssertFalse(source.isPaused)

        source.setPlaying(false)
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await wait("The window's Pause reaches the engine") { controller.engine.state == .paused }
        XCTAssertTrue(source.isPaused)
    }

    func testTheWindowsPlayEndsAHoldAndAnAutomaticPlayDoesNot() async throws {
        let controller = try await loadedController()
        let source = pictureSource(of: controller)
        controller.audioSessionChanged(.personalOutputLost)
        try await wait("Losing the headphones pauses") { controller.engine.state == .paused }
        XCTAssertFalse(controller.play(origin: .automatic))
        XCTAssertTrue(controller.isLocallyHeld)

        source.setPlaying(true)
        XCTAssertFalse(controller.isLocallyHeld, "The window's Play is the viewer's")
        try await wait("The window's Play starts the engine") { controller.engine.state == .playing }
    }

    /// A speed set while paused waits for the next Play. The window's Play
    /// applies it, like the player's.
    func testTheWindowsPlayAppliesASpeedSetWhilePaused() async throws {
        let controller = try await loadedController()
        let source = pictureSource(of: controller)
        let engine = controller.engine
        controller.setRate(0.5)
        // The engine writes a speed in a task of its own.
        await engine.rateTask?.value
        XCTAssertEqual(engine.requestedRate, 0.5, "The first speed reached the engine")
        controller.pause()
        try await wait("The pause lands") { engine.state == .paused }
        // A Prism group's speed, say, arriving while paused.
        controller.setRate(2)
        XCTAssertEqual(controller.requestedRate, 2)
        XCTAssertEqual(engine.requestedRate, 0.5, "A speed set while paused waits for Play")

        source.setPlaying(true)
        try await wait("The window's Play starts the engine") { engine.state == .playing }
        try await wait("The window's Play sends the speed") { engine.requestedRate == 2 }
        await engine.rateTask?.value
        // Measured against the time that really passed, and only once the
        // clock is running: Lucid can take over a second to start the sound
        // again after Play, and a test that is resumed late would otherwise
        // pass at 1x or fail at 2x. The title runs at about twice the clock,
        // and at half of it with the 0.5x the engine last had.
        XCTAssertEqual(engine.appliedRate, 2, "Lucid took the speed")
        let restedAt = engine.currentTime
        try await wait("The clock runs after the window's Play") { engine.currentTime > restedAt + 0.3 }
        let clock = ContinuousClock()
        let began = clock.now
        let from = engine.currentTime
        try await Task.sleep(for: .seconds(2))
        let played = engine.currentTime - from
        let elapsed = began.duration(to: clock.now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        XCTAssertGreaterThan(
            played / seconds, 1.4,
            "The window's Play plays at the speed last asked for: \(played) s of the title in \(seconds) s")
    }
    #endif

    // MARK: AirPlay receiver

    #if os(iOS)
    /// The receiver player can't reach a real receiver in a test, so these
    /// drive `AirPlayVideoHandOff` with the bundled picture as its stream
    /// and read what it asked of its player. A hand-off engaged through the
    /// controller needs a device.
    private func receiver() throws -> (AirPlayVideoHandOff, AirPlayReceiverStream) {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
        let handOff = AirPlayVideoHandOff()
        receivers.append(handOff)
        // The probe makes the player; the stream then replaces it at once.
        handOff.startProbe()
        let stream = AirPlayReceiverStream(url: url, sourceOffset: 0, isTranscode: false,
                                           serverSessionId: nil, showsSubtitleRendition: false)
        return (handOff, stream)
    }

    func testAReceiverStreamStartsPlayingWithNoHold() async throws {
        let (handOff, stream) = try receiver()
        handOff.play(stream, atSourceTime: 0, autoplay: true, rate: 1)
        try await wait("The receiver's player is asked to play", seconds: 10) { handOff.playerRate > 0 }
        XCTAssertFalse(handOff.isPaused)
    }

    func testAReceiverStreamStartedDuringAHoldStaysPausedUntilTheViewersPlay() async throws {
        let (handOff, stream) = try receiver()
        hold.holdUntilPlay()
        handOff.play(stream, atSourceTime: 0, autoplay: true, rate: 1)
        XCTAssertTrue(handOff.isPaused, "Autoplay is refused while held")
        // The hold stays in place until the first seek has landed and
        // applied the play or pause asked for, however long start-up takes.
        try await wait("The stream's first seek lands", seconds: 20) { handOff.initialSeekDone }
        XCTAssertTrue(hold.isHeld)
        XCTAssertEqual(handOff.playerRate, 0, "The stream's first seek doesn't start it")

        // A speed change, and a Play that isn't the viewer's, start nothing.
        handOff.setRate(2)
        handOff.play()
        XCTAssertTrue(handOff.isPaused)
        XCTAssertEqual(handOff.playerRate, 0)

        // The viewer's Play ends the hold before it reaches the receiver.
        hold.end()
        handOff.play()
        try await wait("The receiver's player is asked to play", seconds: 10) { handOff.playerRate > 0 }
    }

    func testAHoldThatBeginsWhileTheReceiverStreamStartsKeepsItPaused() async throws {
        let (handOff, stream) = try receiver()
        handOff.play(stream, atSourceTime: 0, autoplay: true, rate: 1)
        XCTAssertFalse(handOff.isPaused, "Playing was asked for")
        // Before the stream is ready and its first seek has landed.
        hold.interruptionBegan()
        try await wait("The receiver reads the hold once the stream is ready", seconds: 10) { handOff.isPaused }
        XCTAssertEqual(handOff.playerRate, 0)
        try await settle()
        XCTAssertEqual(handOff.playerRate, 0)
    }

    func testAPlayingReceiverTakesNoSpeedChangeAsAPlayOnceHeld() async throws {
        let (handOff, stream) = try receiver()
        handOff.play(stream, atSourceTime: 0, autoplay: true, rate: 1)
        try await wait("The receiver's player is asked to play", seconds: 10) { handOff.playerRate > 0 }
        // The controller pauses the receiver for a hold.
        hold.holdUntilPlay()
        handOff.pause()
        XCTAssertEqual(handOff.playerRate, 0)

        handOff.setRate(1.5)
        handOff.play()
        XCTAssertEqual(handOff.playerRate, 0, "Only the viewer's Play resumes the receiver")
        XCTAssertTrue(handOff.isPaused)
    }
    #endif

    // MARK: Remote commands

    /// The Lock Screen's and Control Centre's skip and position commands
    /// seek through the player, which never starts playback while held;
    /// their Play is the viewer's.
    func testARemotePositionChangeLeavesAHeldPlayerPaused() async throws {
        let file = try audioFile()
        let model = try PlayerPolishFixture.make(in: self).model
        let controller: VividPlaybackController = model.vividPlaybackController
        windows.append(PlaybackHoldFixture.window(for: controller.engine))
        controller.setMuted(true)
        controller.activateAudioSession = { true }
        let epoch = controller.beginLoad(try VividLoadSpec(offlineURL: file, startPosition: 0, audioOnly: true))
        model.activeVividLoadEpoch = epoch
        model.establishedVividLoadEpoch = epoch
        model.startedVividLoadEpoch = epoch
        try await controller.finishLoad(epoch)
        model.duration = 30
        model.currentTime = 0
        controller.play()
        try await wait("The player plays") { model.isPlaying && controller.engine.state == .playing }

        controller.audioSessionChanged(.interruptionBegan)
        try await wait("The controls show the pause") { !model.isPlaying }

        // What the skip and position commands call.
        model.seekTo(seconds: 10)
        model.seekTo(seconds: 4)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(controller.isLocallyHeld, "A seek isn't a Play")
        XCTAssertFalse(controller.shouldPlayWhenReady)
        try await assertStaysPaused(controller, "A remote seek doesn't start a held player")
        XCTAssertFalse(model.isPlaying)
    }
}
