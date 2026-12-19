// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Foundation
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Prism's sync engine, driven by hand: every test passes its own `now`
/// and its own picture of the player, so each rule is checked exactly.
///
/// Peer "A" is the device that started the session unless a test says
/// otherwise; "B" and "C" joined it.
final class PrismSyncEngineTests: XCTestCase {
    // MARK: Fixtures

    private static let movie = PrismTitle(
        mediaType: .movie, tmdbId: "949", imdbId: "tt0113277",
        title: "Heat", year: 1995, durationSeconds: 10_200
    )
    private static let otherMovie = PrismTitle(
        mediaType: .movie, tmdbId: "27205", imdbId: "tt1375666",
        title: "Inception", year: 2010, durationSeconds: 8_880
    )

    private var movie: PrismTitle { Self.movie }
    private var otherMovie: PrismTitle { Self.otherMovie }

    private func snapshot(
        title: PrismTitle? = PrismSyncEngineTests.movie,
        position: Double = 0,
        playing: Bool = true,
        ready: Bool = true,
        buffering: Bool = false,
        rate: Double = 1,
        canNudge: Bool = true,
        held: Bool = false
    ) -> PrismPlayerSnapshot {
        PrismPlayerSnapshot(
            title: title, position: position, isPlaying: playing, isReady: ready,
            isBuffering: buffering, rate: rate, canNudgeRate: canNudge, isLocallyHeld: held
        )
    }

    private func state(
        counter: UInt64, origin: PrismPeerID,
        title: PrismTitle = PrismSyncEngineTests.movie,
        playing: Bool = true, position: Double, anchor: Double, rate: Double = 1
    ) -> PrismPlaybackState {
        PrismPlaybackState(
            revision: PrismRevision(counter: counter, origin: origin),
            title: title, isPlaying: playing, position: position, anchorTime: anchor, rate: rate
        )
    }

    private func message(_ state: PrismPlaybackState) -> PrismWireMessage {
        PrismWireMessage(.state(state))
    }

    private func ping(_ sentAt: Double, to peer: PrismPeerID) -> PrismEffect {
        .send(PrismWireMessage(.ping(sentAt: sentAt)), to: peer)
    }

    /// The device that started the session, with the group playing `movie`
    /// from `position` since `now`. Revision 1 is its seed.
    private func seededEngine(
        id: PrismPeerID = "A", position: Double = 0, playing: Bool = true, rate: Double = 1, now: Double = 100
    ) -> PrismSyncEngine {
        var engine = PrismSyncEngine(localID: id, mayStartGroup: true)
        _ = engine.start(now: now)
        _ = engine.tick(snapshot: snapshot(position: position, playing: playing, rate: rate), now: now)
        return engine
    }

    /// A device that joined and has just taken the group's state from "A",
    /// with its player already in step. "A" is a known peer afterwards.
    private func joinedEngine(
        id: PrismPeerID = "B", group: PrismPlaybackState, now: Double
    ) -> PrismSyncEngine {
        var engine = PrismSyncEngine(localID: id, mayStartGroup: false)
        _ = engine.start(now: now)
        let inStep = snapshot(
            title: group.title, position: group.position(atSenderTime: now),
            playing: group.isPlaying, rate: group.rate
        )
        _ = engine.handle(message(group), from: "A", snapshot: inStep, now: now)
        return engine
    }

    // MARK: Reading effects

    private func broadcastStates(_ effects: [PrismEffect]) -> [PrismPlaybackState] {
        effects.compactMap { effect -> PrismPlaybackState? in
            guard case .broadcast(let message) = effect, case .state(let state) = message.body else { return nil }
            return state
        }
    }

    private func commands(_ effects: [PrismEffect]) -> [PrismPlayerCommand] {
        effects.compactMap { effect -> PrismPlayerCommand? in
            guard case .apply(let command) = effect else { return nil }
            return command
        }
    }

    private func loadedTitles(_ effects: [PrismEffect]) -> [PrismTitle] {
        effects.compactMap { effect -> PrismTitle? in
            guard case .loadTitle(let title) = effect else { return nil }
            return title
        }
    }

    private func pingedPeers(_ effects: [PrismEffect]) -> [PrismPeerID] {
        effects.compactMap { effect -> PrismPeerID? in
            guard case .send(let message, let peer) = effect, case .ping = message.body else { return nil }
            return peer
        }
    }

    /// The speed of the single rate change in `effects`.
    private func onlyRateChange(
        _ effects: [PrismEffect], file: StaticString = #filePath, line: UInt = #line
    ) -> Double? {
        guard effects.count == 1, case .apply(.setRate(let rate)) = effects[0] else {
            XCTFail("Expected one rate change, got \(effects)", file: file, line: line)
            return nil
        }
        return rate
    }

    // MARK: Revisions and states

    func testRevisionsOrderByCounterThenOrigin() {
        XCTAssertLessThan(PrismRevision(counter: 1, origin: "Z"), PrismRevision(counter: 2, origin: "A"))
        XCTAssertLessThan(PrismRevision(counter: 2, origin: "A"), PrismRevision(counter: 2, origin: "B"))
        XCTAssertFalse(PrismRevision(counter: 2, origin: "B") < PrismRevision(counter: 2, origin: "B"))
        XCTAssertLessThan(PrismRevision.zero, PrismRevision(counter: 1, origin: ""))
        XCTAssertLessThan(PrismRevision.zero, PrismRevision(counter: 0, origin: "A"))
        XCTAssertEqual(PrismRevision.zero, PrismRevision(counter: 0, origin: ""))
    }

    func testAPlayingStateMovesWithTheSenderClock() {
        let playing = state(counter: 1, origin: "A", position: 50, anchor: 1_000, rate: 2)
        XCTAssertEqual(playing.position(atSenderTime: 1_000), 50)
        XCTAssertEqual(playing.position(atSenderTime: 1_003), 56)
        // Before the anchor it has not started moving yet.
        XCTAssertEqual(playing.position(atSenderTime: 990), 50)
    }

    func testAPausedStateStaysWhereItIs() {
        let paused = state(counter: 1, origin: "A", playing: false, position: 50, anchor: 1_000, rate: 2)
        XCTAssertEqual(paused.position(atSenderTime: 1_000), 50)
        XCTAssertEqual(paused.position(atSenderTime: 5_000), 50)
    }

    // MARK: Start and seeding

    func testStartBroadcastsHello() {
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: true)
        let effects = engine.start(now: 100)

        XCTAssertEqual(effects, [.broadcast(PrismWireMessage(.hello))])
        XCTAssertNil(engine.groupState)
        XCTAssertEqual(engine.peerCount, 0)
        XCTAssertFalse(engine.isNudging)
        XCTAssertFalse(engine.hasPendingApply)
        XCTAssertNil(engine.requestedTitle)
        XCTAssertNil(engine.expectedPosition(at: 100))
    }

    func testTheInitiatorSeedsTheGroupOnItsFirstReadyTick() {
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: true)
        _ = engine.start(now: 100)

        // Nothing loaded, then loaded but not ready: nothing to offer yet.
        let idle = engine.tick(snapshot: .idle, now: 100.25)
        let loading = engine.tick(snapshot: snapshot(position: 30, ready: false), now: 100.5)
        XCTAssertEqual(idle, [])
        XCTAssertEqual(loading, [])
        XCTAssertNil(engine.groupState)

        let effects = engine.tick(snapshot: snapshot(position: 30, rate: 1.25), now: 101)
        let seed = state(counter: 1, origin: "A", position: 30, anchor: 101, rate: 1.25)
        XCTAssertEqual(effects, [.broadcast(message(seed))])
        XCTAssertEqual(engine.groupState, seed)
        XCTAssertEqual(engine.expectedPosition(at: 105), 35)

        // It seeds once.
        let next = engine.tick(snapshot: snapshot(position: 31.25, rate: 1.25), now: 102)
        XCTAssertEqual(next, [])
        XCTAssertEqual(engine.groupState, seed)
    }

    func testTheInitiatorSeedsAPausedPlayerAsPaused() {
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: true)
        _ = engine.start(now: 100)

        let effects = engine.tick(snapshot: snapshot(position: 12, playing: false), now: 100)

        XCTAssertEqual(
            effects,
            [.broadcast(message(state(counter: 1, origin: "A", playing: false, position: 12, anchor: 100)))]
        )
    }

    func testANonInitiatorWaitsForTheGroupBeforeOfferingItsOwnPlayback() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let ready = snapshot(position: 12)

        for now in [100, 101, 102, 103, 103.9] {
            let effects = engine.tick(snapshot: ready, now: now)
            XCTAssertEqual(effects, [], "Seeded too early, at \(now)")
        }
        XCTAssertNil(engine.groupState)

        // Nobody answered within the seed timeout, so it offers its own.
        let effects = engine.tick(snapshot: ready, now: 104)
        let seed = state(counter: 1, origin: "B", position: 12, anchor: 104)
        XCTAssertEqual(effects, [.broadcast(message(seed))])
        XCTAssertEqual(engine.groupState, seed)
    }

    func testTheSeedTimeoutIsConfigurable() {
        var configuration = PrismSyncEngine.Configuration()
        configuration.seedTimeout = 10
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false, configuration: configuration)
        _ = engine.start(now: 100)

        let early = engine.tick(snapshot: snapshot(position: 12), now: 109)
        let due = engine.tick(snapshot: snapshot(position: 12), now: 110)

        XCTAssertEqual(early, [])
        XCTAssertEqual(broadcastStates(due).count, 1)
    }

    func testANonInitiatorThatGotTheGroupStateNeverSeeds() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let group = state(counter: 1, origin: "A", position: 500, anchor: 101)
        _ = engine.handle(message(group), from: "A", snapshot: snapshot(position: 12, playing: false), now: 101)

        // Long past the seed timeout.
        let effects = engine.tick(snapshot: snapshot(position: 509), now: 110)

        XCTAssertEqual(broadcastStates(effects), [])
        XCTAssertEqual(engine.groupState?.revision, PrismRevision(counter: 1, origin: "A"))
    }

    func testNothingIsSeededWithoutATitle() {
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: true)
        _ = engine.start(now: 100)

        let effects = engine.tick(snapshot: snapshot(title: nil, position: 30), now: 200)

        XCTAssertEqual(effects, [])
        XCTAssertNil(engine.groupState)
    }

    // MARK: Local intents

    func testLocalIntentsBroadcastStatesWithIncreasingRevisions() {
        var engine = seededEngine(position: 30, now: 101)

        // Pause 9 s in.
        let paused = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 39, playing: false), now: 110)
        let pausedState = state(counter: 2, origin: "A", playing: false, position: 39, anchor: 110)
        XCTAssertEqual(paused, [.broadcast(message(pausedState))])
        XCTAssertEqual(engine.groupState, pausedState)

        // Play again.
        let played = engine.handleLocalIntent(.play, snapshot: snapshot(position: 39), now: 120)
        let playedState = state(counter: 3, origin: "A", position: 39, anchor: 120)
        XCTAssertEqual(played, [.broadcast(message(playedState))])

        // Seek.
        let sought = engine.handleLocalIntent(.seek(to: 300), snapshot: snapshot(position: 300), now: 121)
        let soughtState = state(counter: 4, origin: "A", position: 300, anchor: 121)
        XCTAssertEqual(sought, [.broadcast(message(soughtState))])

        // Speed.
        let sped = engine.handleLocalIntent(.rate(1.5), snapshot: snapshot(position: 301, rate: 1.5), now: 122)
        let spedState = state(counter: 5, origin: "A", position: 301, anchor: 122, rate: 1.5)
        XCTAssertEqual(sped, [.broadcast(message(spedState))])

        // On to another title.
        let moved = engine.handleLocalIntent(
            .titleChanged(otherMovie, position: 0, permitsPlay: true),
            snapshot: snapshot(title: otherMovie, position: 0, rate: 1.5), now: 130
        )
        let movedState = state(counter: 6, origin: "A", title: otherMovie, position: 0, anchor: 130, rate: 1.5)
        XCTAssertEqual(moved, [.broadcast(message(movedState))])
        XCTAssertEqual(engine.groupState, movedState)
        XCTAssertEqual(engine.requestedTitle, otherMovie)
        XCTAssertFalse(engine.hasPendingApply)
    }

    func testATitleChangeStartsTheGroupPlaying() {
        var engine = seededEngine(position: 30, playing: false, now: 101)

        let effects = engine.handleLocalIntent(
            .titleChanged(otherMovie, position: 5, permitsPlay: true), snapshot: snapshot(title: otherMovie, position: 5), now: 110
        )

        XCTAssertEqual(
            effects,
            [.broadcast(message(state(counter: 2, origin: "A", title: otherMovie, position: 5, anchor: 110)))]
        )
    }

    func testATitleChangeOnAHeldPlayerIsAnnouncedPaused() {
        // An intro moving on to the film, Next Up or a queue loads the next
        // title paused while the player is held for a call, so the group
        // mustn't be told it plays: every other device would start it.
        var engine = seededEngine(position: 30, now: 101)
        let held = snapshot(title: otherMovie, position: 0, playing: false, held: true)

        let effects = engine.handleLocalIntent(.titleChanged(otherMovie, position: 0, permitsPlay: true), snapshot: held, now: 110)

        let announced = state(counter: 2, origin: "A", title: otherMovie, playing: false, position: 0, anchor: 110)
        XCTAssertEqual(effects, [.broadcast(message(announced))])
        XCTAssertEqual(engine.groupState, announced)
        XCTAssertEqual(engine.requestedTitle, otherMovie)
        XCTAssertFalse(engine.positionIsBehindGroup)

        // Nothing starts it while the hold lasts or once it clears.
        XCTAssertEqual(commands(engine.tick(snapshot: held, now: 112)), [])
        let released = snapshot(title: otherMovie, position: 0, playing: false)
        XCTAssertEqual(commands(engine.tick(snapshot: released, now: 113)), [])
        // The viewer's Play, which ends the hold, starts the group.
        let playing = snapshot(title: otherMovie, position: 0, playing: true)
        XCTAssertEqual(
            engine.handleLocalIntent(.play, snapshot: playing, now: 120),
            [.broadcast(message(state(counter: 3, origin: "A", title: otherMovie, position: 0, anchor: 120)))]
        )
    }

    func testATitleChangeThatFindsTheHoldBegunSinceItWasPreparedIsAnnouncedPaused() {
        // The title was prepared with nothing held (a Next Up countdown that
        // ran out), and working out what to call it for the group took a
        // moment. A call began meanwhile: the player is read when the change
        // is announced, so it goes out paused.
        var engine = seededEngine(position: 30, now: 101)
        let prepared = snapshot(title: otherMovie, position: 0, playing: false)
        XCTAssertFalse(prepared.isLocallyHeld)
        var announcedAt = prepared
        announcedAt.isLocallyHeld = true

        let effects = engine.handleLocalIntent(.titleChanged(otherMovie, position: 0, permitsPlay: true), snapshot: announcedAt, now: 110)

        XCTAssertEqual(broadcastStates(effects).map(\.isPlaying), [false])
        XCTAssertEqual(broadcastStates(effects).map(\.title), [otherMovie])
    }

    func testATitleChangeOnAHeldPlayerPausesAGroupThatWasPlaying() {
        // "B" in a group that plays: its held player moves on to another
        // title, and the group follows it there paused.
        var engine = joinedEngine(group: state(counter: 1, origin: "A", position: 0, anchor: 100), now: 100)
        _ = engine.tick(snapshot: snapshot(position: 10, playing: false, held: true), now: 110)
        XCTAssertTrue(engine.positionIsBehindGroup)

        let held = snapshot(title: otherMovie, position: 0, playing: false, held: true)
        let effects = engine.handleLocalIntent(.titleChanged(otherMovie, position: 0, permitsPlay: true), snapshot: held, now: 111)

        XCTAssertEqual(
            effects,
            [.broadcast(message(state(counter: 2, origin: "B", title: otherMovie, playing: false, position: 0, anchor: 111)))]
        )
        XCTAssertFalse(engine.positionIsBehindGroup, "A new title starts level")
    }

    func testASeekBelowZeroGoesToTheStart() {
        var engine = seededEngine(position: 30, now: 101)

        let effects = engine.handleLocalIntent(.seek(to: -5), snapshot: snapshot(position: 0), now: 105)

        XCTAssertEqual(broadcastStates(effects).first?.position, 0)
        XCTAssertEqual(engine.expectedPosition(at: 105), 0)
    }

    func testAnIntentFromAPlayerThatIsNotReadyUsesTheGroupPosition() {
        var engine = seededEngine(position: 30, now: 101)

        // The player is still loading and reports 0; the group is at 39.
        let effects = engine.handleLocalIntent(
            .pause, snapshot: snapshot(position: 0, playing: false, ready: false), now: 110
        )

        XCTAssertEqual(
            effects,
            [.broadcast(message(state(counter: 2, origin: "A", playing: false, position: 39, anchor: 110)))]
        )
    }

    func testAPauseWhileThePlayerStillShowsAnotherTitleNeverSharesThatTitlesPosition() {
        // The group went on to another title. "B" still shows the old one,
        // an hour in, for the moment the new one takes to load.
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)
        let next = state(counter: 2, origin: "A", title: otherMovie, position: 0, anchor: 1_100)
        _ = engine.handle(message(next), from: "A", snapshot: snapshot(position: 3_600), now: 1_100)
        XCTAssertTrue(engine.hasPendingApply)

        // The viewer pauses what is on screen.
        let effects = engine.handleLocalIntent(
            .pause, snapshot: snapshot(position: 3_605, playing: false), now: 1_105
        )

        // Whether the pause is shared or dropped, the old title's position
        // must not become the group's: the new title is five seconds in.
        for shared in broadcastStates(effects) {
            XCTAssertEqual(shared.title, otherMovie)
            XCTAssertEqual(shared.position, 5, accuracy: 0.001, "The group was sent another title's position")
        }
        XCTAssertEqual(engine.expectedPosition(at: 1_105) ?? -1, 5, accuracy: 0.001)
        XCTAssertTrue(engine.hasPendingApply, "The group's title still has to reach this player")
    }

    func testASeekInAnotherTitleIsNotSharedWithTheGroup() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)
        let next = state(counter: 2, origin: "A", title: otherMovie, position: 0, anchor: 1_100)
        _ = engine.handle(message(next), from: "A", snapshot: snapshot(position: 3_600), now: 1_100)
        let before = engine.groupState

        // A seek in the old title says nothing about where the group is in
        // the new one.
        let effects = engine.handleLocalIntent(.seek(to: 4_000), snapshot: snapshot(position: 4_000), now: 1_105)

        XCTAssertEqual(broadcastStates(effects), [])
        XCTAssertEqual(engine.groupState, before)
        XCTAssertTrue(engine.hasPendingApply)
    }

    func testBeforeThereIsAGroupStateAnIntentBuildsOnTheLocalPlayer() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        let effects = engine.handleLocalIntent(.play, snapshot: snapshot(position: 50, playing: false), now: 100.5)

        let expected = state(counter: 1, origin: "B", position: 50, anchor: 100.5)
        XCTAssertEqual(effects, [.broadcast(message(expected))])
        XCTAssertEqual(engine.groupState, expected)
    }

    func testWithoutAGroupStateOrATitleIntentsAreDropped() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        let intents: [PrismLocalIntent] = [.play, .pause, .seek(to: 40), .rate(2)]
        for intent in intents {
            let effects = engine.handleLocalIntent(intent, snapshot: .idle, now: 101)
            XCTAssertEqual(effects, [], "\(intent)")
        }
        XCTAssertNil(engine.groupState)
    }

    // MARK: Anti-echo

    func testIntentsThatWouldNotChangeTheGroupAreDropped() {
        var engine = seededEngine(position: 30, now: 101)
        let before = engine.groupState
        // 10 s on, the group is at 40.
        let playing = snapshot(position: 40)

        let noOps: [PrismLocalIntent] = [
            .play,
            .seek(to: 40),
            .seek(to: 40.4),
            .seek(to: 39.6),
            .rate(1),
            .rate(1.005),
            .titleChanged(movie, position: 0, permitsPlay: true),
            // The same movie as another server knows it.
            .titleChanged(PrismTitle(mediaType: .movie, imdbId: "tt0113277", title: "Heat (1995)"), position: 700, permitsPlay: true),
        ]
        for intent in noOps {
            let effects = engine.handleLocalIntent(intent, snapshot: playing, now: 111)
            XCTAssertEqual(effects, [], "\(intent) should not be broadcast")
        }
        XCTAssertEqual(engine.groupState, before)
    }

    func testAPausedGroupDropsPauseAndSeeksToWhereItAlreadyIs() {
        var engine = seededEngine(position: 30, now: 101)
        _ = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 39, playing: false), now: 110)
        let before = engine.groupState
        let paused = snapshot(position: 39, playing: false)

        // Long after: a paused group does not move.
        let noOps: [PrismLocalIntent] = [.pause, .seek(to: 39), .seek(to: 39.3), .seek(to: 38.7)]
        for intent in noOps {
            let effects = engine.handleLocalIntent(intent, snapshot: paused, now: 500)
            XCTAssertEqual(effects, [], "\(intent) should not be broadcast")
        }
        XCTAssertEqual(engine.groupState, before)
    }

    func testMalformedIntentsAreDropped() {
        var engine = seededEngine(position: 30, now: 101)
        let before = engine.groupState

        let malformed: [PrismLocalIntent] = [
            .seek(to: .nan), .seek(to: .infinity), .seek(to: -.infinity),
            .rate(0), .rate(-1), .rate(.nan), .rate(.infinity),
        ]
        for intent in malformed {
            let effects = engine.handleLocalIntent(intent, snapshot: snapshot(position: 40), now: 111)
            XCTAssertEqual(effects, [], "\(intent)")
        }
        XCTAssertEqual(engine.groupState, before)
    }

    func testDroppedIntentsDoNotUseUpRevisions() {
        var engine = seededEngine(position: 30, now: 101)
        _ = engine.handleLocalIntent(.play, snapshot: snapshot(position: 40), now: 111)
        _ = engine.handleLocalIntent(.seek(to: 40), snapshot: snapshot(position: 40), now: 111)
        _ = engine.handleLocalIntent(.rate(1), snapshot: snapshot(position: 40), now: 111)

        let effects = engine.handleLocalIntent(.seek(to: 900), snapshot: snapshot(position: 900), now: 112)

        XCTAssertEqual(broadcastStates(effects).first?.revision, PrismRevision(counter: 2, origin: "A"))
    }

    func testASeekJustOutsideTheToleranceIsBroadcast() {
        var engine = seededEngine(position: 30, now: 101)

        let effects = engine.handleLocalIntent(.seek(to: 40.75), snapshot: snapshot(position: 40.75), now: 111)

        XCTAssertEqual(
            effects,
            [.broadcast(message(state(counter: 2, origin: "A", position: 40.75, anchor: 111)))]
        )
    }

    func testReportingBackWhatTheGroupJustAppliedBroadcastsNothing() {
        // "B" follows the group, then its player reports the changes Prism
        // itself made, a moment later, as if the viewer had made them.
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let group = state(counter: 4, origin: "A", position: 600, anchor: 100, rate: 1.5)
        let applied = engine.handle(
            message(group), from: "A", snapshot: snapshot(position: 0, playing: false), now: 100
        )
        XCTAssertEqual(commands(applied), [.setRate(1.5), .seek(to: 600), .play])

        let after = snapshot(position: 600.3, rate: 1.5)
        let echoes: [PrismLocalIntent] = [.rate(1.5), .seek(to: 600), .play]
        for intent in echoes {
            let effects = engine.handleLocalIntent(intent, snapshot: after, now: 100.2)
            XCTAssertEqual(effects, [], "\(intent) echoed back to the group")
        }
        XCTAssertEqual(engine.groupState?.revision, PrismRevision(counter: 4, origin: "A"))
    }

    // MARK: Receiving states

    func testANewerStateIsAppliedWithClockOffsetCompensation() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        // A pong first: "A"'s clock is 10 s ahead of this device's.
        let pong = PrismWireMessage(.pong(pingSentAt: 100, receivedAt: 110.25, repliedAt: 110.5))
        let afterPong = engine.handle(pong, from: "A", snapshot: .idle, now: 100.75)
        XCTAssertEqual(
            afterPong, [.send(PrismWireMessage(.hello), to: "A"), ping(100.75, to: "A")],
            "A peer not seen before is asked for the state and probed"
        )
        XCTAssertEqual(engine.clock.offset(for: "A"), 10)

        // "A" says: playing at double speed, at 50 when its clock read
        // 1000. That was 990 here, and it is 992 now, so playback is at 54.
        let incoming = state(counter: 1, origin: "A", position: 50, anchor: 1_000, rate: 2)
        let effects = engine.handle(
            message(incoming), from: "A", snapshot: snapshot(position: 0, playing: false, rate: 1), now: 992
        )

        XCTAssertEqual(effects, [.apply(.setRate(2)), .apply(.seek(to: 54)), .apply(.play)])
        XCTAssertEqual(engine.groupState?.anchorTime, 990, "The anchor is kept on this device's clock")
        XCTAssertEqual(engine.groupState?.revision, PrismRevision(counter: 1, origin: "A"))
        XCTAssertEqual(engine.expectedPosition(at: 992), 54)
        XCTAssertFalse(engine.hasPendingApply)
    }

    func testWithoutAClockEstimateThePeerClockIsTakenAsOurs() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 990)

        let incoming = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        let effects = engine.handle(
            message(incoming), from: "A", snapshot: snapshot(position: 0, playing: false), now: 1_003
        )

        XCTAssertEqual(commands(effects), [.seek(to: 53), .play])
        XCTAssertEqual(engine.groupState?.anchorTime, 1_000)
    }

    func testANewerPausedStateSeeksThenPauses() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        let paused = state(counter: 2, origin: "A", playing: false, position: 80, anchor: 1_010)
        let effects = engine.handle(message(paused), from: "A", snapshot: snapshot(position: 76), now: 1_013)

        XCTAssertEqual(effects, [.apply(.seek(to: 80)), .apply(.pause)])
        XCTAssertEqual(engine.expectedPosition(at: 2_000), 80)
    }

    func testAStateThePlayerAlreadyMatchesAppliesNothing() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        // Rewritten by "A" with a newer revision but describing the same
        // playback: 5 s on, the player is within the ignored drift of 55.
        let same = state(counter: 2, origin: "A", position: 55, anchor: 1_005)
        let effects = engine.handle(message(same), from: "A", snapshot: snapshot(position: 55.2), now: 1_005)

        XCTAssertEqual(effects, [])
        XCTAssertEqual(engine.groupState?.revision, PrismRevision(counter: 2, origin: "A"))
    }

    func testOnlyASpeedChangeSetsOnlyTheRate() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        let faster = state(counter: 2, origin: "A", position: 60, anchor: 1_010, rate: 1.5)
        let effects = engine.handle(message(faster), from: "A", snapshot: snapshot(position: 60), now: 1_010)

        XCTAssertEqual(effects, [.apply(.setRate(1.5))])
    }

    func testOlderAndEqualRevisionsAreIgnored() {
        let group = state(counter: 5, origin: "B", position: 50, anchor: 1_000)
        var engine = joinedEngine(id: "C", group: group, now: 1_000)
        let adopted = engine.groupState
        let player = snapshot(position: 0, playing: false)

        let stale = [
            // Older counter, whoever wrote it.
            state(counter: 4, origin: "Z", playing: false, position: 900, anchor: 1_001),
            // The very same revision again.
            state(counter: 5, origin: "B", position: 50, anchor: 1_000),
            // The same counter from an origin that loses the tie.
            state(counter: 5, origin: "A", playing: false, position: 900, anchor: 1_001),
            state(counter: 0, origin: "", position: 1, anchor: 1),
        ]
        for old in stale {
            let effects = engine.handle(message(old), from: "A", snapshot: player, now: 1_002)
            if old.revision == adopted?.revision {
                XCTAssertEqual(effects, [], "The same revision again needs nothing")
            } else {
                // An older state is never adopted; its sender gets the
                // current one back instead.
                XCTAssertEqual(effects, [.send(message(try XCTUnwrap(adopted)), to: "A")],
                               "Revision \(old.revision) should be answered with the current state")
            }
        }
        XCTAssertEqual(engine.groupState, adopted)
        XCTAssertFalse(engine.hasPendingApply)
    }

    func testOurOwnStateEchoedBackIsIgnored() throws {
        var engine = seededEngine(position: 30, now: 101)
        _ = engine.peersJoined(["B"], now: 101)
        _ = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 39, playing: false), now: 110)
        let own = try XCTUnwrap(engine.groupState)

        // "B" passes our state straight back, as a joiner's reply would.
        let effects = engine.handle(message(own), from: "B", snapshot: snapshot(position: 60), now: 131)

        XCTAssertEqual(effects, [])
        XCTAssertEqual(engine.groupState, own)
    }

    func testLocalRevisionsCarryOnFromTheHighestCounterSeen() {
        let group = state(counter: 7, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        let effects = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 60, playing: false), now: 1_010)

        XCTAssertEqual(broadcastStates(effects).first?.revision, PrismRevision(counter: 8, origin: "B"))
    }

    func testMalformedStatesAreIgnored() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        _ = engine.peersJoined(["A"], now: 100)

        let malformed = [
            state(counter: 1, origin: "A", position: .nan, anchor: 100),
            state(counter: 2, origin: "A", position: .infinity, anchor: 100),
            state(counter: 3, origin: "A", position: 10, anchor: .infinity),
            state(counter: 4, origin: "A", position: 10, anchor: .nan),
            state(counter: 5, origin: "A", position: 10, anchor: 100, rate: 0),
            state(counter: 6, origin: "A", position: 10, anchor: 100, rate: -1),
            state(counter: 7, origin: "A", position: 10, anchor: 100, rate: .nan),
            state(counter: 8, origin: "A", position: 10, anchor: 100, rate: .infinity),
        ]
        for bad in malformed {
            let effects = engine.handle(message(bad), from: "A", snapshot: snapshot(position: 0), now: 100)
            XCTAssertEqual(effects, [], "Revision \(bad.revision)")
        }
        XCTAssertNil(engine.groupState)
    }

    func testANegativeIncomingPositionIsTakenAsTheStart() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        let incoming = state(counter: 1, origin: "A", playing: false, position: -30, anchor: 100)
        let effects = engine.handle(message(incoming), from: "A", snapshot: snapshot(position: 20), now: 100)

        XCTAssertEqual(commands(effects), [.seek(to: 0), .pause])
        XCTAssertEqual(engine.groupState?.position, 0)
    }

    func testAReceivedTitleIsSanitisedBeforeItIsKeptOrLoaded() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let hostile = PrismTitle(
            mediaType: .movie, tmdbId: "949; DROP", imdbId: "TT0113277", tvdbId: "0",
            seasonNumber: 4, episodeNumber: 2,
            title: "He\u{0}at ://evil.example/x?token=1", seriesTitle: "x", year: 99_999, durationSeconds: -1
        )

        let incoming = state(counter: 1, origin: "A", title: hostile, position: 10, anchor: 100)
        let effects = engine.handle(message(incoming), from: "A", snapshot: .idle, now: 100)

        let clean = PrismTitle(mediaType: .movie, imdbId: "tt0113277", title: "Heat")
        XCTAssertEqual(hostile.sanitised(), clean)
        XCTAssertEqual(loadedTitles(effects), [clean])
        XCTAssertEqual(engine.groupState?.title, clean)
        XCTAssertEqual(engine.requestedTitle, clean)
    }

    // MARK: Converging

    func testTwoPeersActingAtOnceConvergeOnTheSameState() throws {
        // "A" started the session; "B" joined and follows it.
        var a = seededEngine(id: "A", position: 100, now: 100)
        _ = a.peersJoined(["B"], now: 100)
        let seed = try XCTUnwrap(a.groupState)
        var b = joinedEngine(id: "B", group: seed, now: 100)

        // At the same moment, before either hears the other, "A" pauses
        // and "B" seeks. Both take counter 2.
        let fromA = broadcastStates(
            a.handleLocalIntent(.pause, snapshot: snapshot(position: 110, playing: false), now: 110)
        )
        let fromB = broadcastStates(
            b.handleLocalIntent(.seek(to: 500), snapshot: snapshot(position: 500), now: 110)
        )
        let stateA = try XCTUnwrap(fromA.first)
        let stateB = try XCTUnwrap(fromB.first)
        XCTAssertEqual(stateA.revision, PrismRevision(counter: 2, origin: "A"))
        XCTAssertEqual(stateB.revision, PrismRevision(counter: 2, origin: "B"))

        // The messages cross. "B" outranks "A", so "B" keeps its own...
        let atB = b.handle(message(stateA), from: "A", snapshot: snapshot(position: 500), now: 110.5)
        // (and sends it to "A", which lost the tie, in case it missed it)
        XCTAssertEqual(atB, [.send(message(stateB), to: "A")])
        // ...and "A" gives way: it seeks and plays again.
        let atA = a.handle(message(stateB), from: "B", snapshot: snapshot(position: 110, playing: false), now: 110.5)
        XCTAssertEqual(commands(atA), [.seek(to: 500.5), .play])

        XCTAssertEqual(a.groupState, b.groupState)
        XCTAssertEqual(a.groupState?.revision, PrismRevision(counter: 2, origin: "B"))
        XCTAssertEqual(a.groupState?.isPlaying, true)

        // Whoever acts next outranks both.
        let next = broadcastStates(
            a.handleLocalIntent(.pause, snapshot: snapshot(position: 520, playing: false), now: 130)
        )
        XCTAssertEqual(next.first?.revision, PrismRevision(counter: 3, origin: "A"))
    }

    func testThreePeersConvergeWhateverOrderTheStatesArriveIn() {
        let seed = state(counter: 1, origin: "A", position: 100, anchor: 100)
        let competing = [
            state(counter: 2, origin: "A", playing: false, position: 110, anchor: 110),
            state(counter: 2, origin: "B", position: 500, anchor: 110),
            state(counter: 2, origin: "C", position: 900, anchor: 110, rate: 1.5),
        ]
        let orders = [[0, 1, 2], [2, 1, 0], [1, 2, 0], [2, 0, 1]]

        var results: [PrismPlaybackState?] = []
        for order in orders {
            // "D" only listens.
            var engine = PrismSyncEngine(localID: "D", mayStartGroup: false)
            _ = engine.start(now: 100)
            _ = engine.handle(message(seed), from: "A", snapshot: snapshot(position: 100), now: 100)
            for index in order {
                let sender = competing[index].revision.origin
                _ = engine.handle(message(competing[index]), from: sender, snapshot: snapshot(position: 110), now: 110)
            }
            results.append(engine.groupState)
        }

        for result in results {
            XCTAssertEqual(result, competing[2], "The highest origin wins the tie everywhere")
        }
    }

    // MARK: Joining mid-playback

    func testALateJoinerLoadsTheTitleOnceThenGoesToTheLivePosition() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        // The group has been playing for a while; "B" has nothing loaded.
        let first = state(counter: 3, origin: "A", position: 600, anchor: 100)
        let onState = engine.handle(message(first), from: "A", snapshot: .idle, now: 100)
        XCTAssertEqual(onState, [.send(PrismWireMessage(.hello), to: "A"), ping(100, to: "A"), .loadTitle(movie)])
        XCTAssertTrue(engine.hasPendingApply)
        XCTAssertEqual(engine.requestedTitle, movie)

        // "A" seeks while "B" is still loading: no second load.
        let second = state(counter: 4, origin: "A", position: 700, anchor: 100.5)
        let onSecondState = engine.handle(message(second), from: "A", snapshot: .idle, now: 100.5)
        XCTAssertEqual(onSecondState, [])

        // Nor on the ticks while it loads.
        let stillIdle = engine.tick(snapshot: .idle, now: 101)
        XCTAssertEqual(loadedTitles(stillIdle), [])
        XCTAssertEqual(commands(stillIdle), [])

        // The title is in the player but can't take commands yet.
        let loading = engine.tick(snapshot: snapshot(position: 0, playing: false, ready: false), now: 102)
        XCTAssertEqual(loadedTitles(loading), [])
        XCTAssertEqual(commands(loading), [])
        XCTAssertTrue(engine.hasPendingApply)

        // Ready: straight to where the group is now, 4.5 s after the seek.
        let ready = engine.tick(snapshot: snapshot(position: 0, playing: false), now: 105)
        XCTAssertEqual(ready, [.apply(.seek(to: 704.5)), .apply(.play)])
        XCTAssertFalse(engine.hasPendingApply)

        // And it is applied once.
        let after = engine.tick(snapshot: snapshot(position: 705.5), now: 106)
        XCTAssertEqual(after, [])
        XCTAssertEqual(engine.groupState?.revision, PrismRevision(counter: 4, origin: "A"), "A joiner never seeds")
    }

    func testALateJoinerNeverBroadcastsItsOwnPosition() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let group = state(counter: 3, origin: "A", position: 600, anchor: 100)

        var all: [PrismEffect] = []
        all += engine.handle(message(group), from: "A", snapshot: .idle, now: 100)
        all += engine.tick(snapshot: .idle, now: 101)
        all += engine.tick(snapshot: snapshot(position: 0, playing: false, ready: false), now: 102)
        all += engine.tick(snapshot: snapshot(position: 0, playing: false), now: 105)
        all += engine.tick(snapshot: snapshot(position: 605.9), now: 106)
        // Long past the seed timeout as well.
        all += engine.tick(snapshot: snapshot(position: 620), now: 120)

        XCTAssertEqual(broadcastStates(all), [])
        XCTAssertEqual(engine.groupState?.revision, PrismRevision(counter: 3, origin: "A"))
    }

    func testAJoinerThatAlreadyShowsTheTitleIsNotAskedToLoadIt() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        // This server knows the movie by its IMDb ID only.
        let local = PrismTitle(mediaType: .movie, imdbId: "tt0113277", title: "Heat", year: 1995)

        let group = state(counter: 3, origin: "A", position: 600, anchor: 100)
        let effects = engine.handle(
            message(group), from: "A", snapshot: snapshot(title: local, position: 0, playing: false), now: 100
        )

        XCTAssertEqual(loadedTitles(effects), [])
        XCTAssertEqual(commands(effects), [.seek(to: 600), .play])
        XCTAssertNil(engine.requestedTitle)
    }

    func testAMoveToAnotherTitleAsksForOneLoadOfTheNewTitle() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        // The group goes on to the next title while "B" still shows the old one.
        let next = state(counter: 2, origin: "A", title: otherMovie, position: 0, anchor: 1_100)
        let onMove = engine.handle(message(next), from: "A", snapshot: snapshot(position: 150), now: 1_100)
        XCTAssertEqual(onMove, [.loadTitle(otherMovie)])
        XCTAssertTrue(engine.hasPendingApply)

        let whileLoading = engine.tick(snapshot: snapshot(position: 151), now: 1_105)
        XCTAssertEqual(loadedTitles(whileLoading), [])
        XCTAssertEqual(commands(whileLoading), [], "The old title is left alone while the new one loads")

        let loaded = engine.tick(snapshot: snapshot(title: otherMovie, position: 0, playing: false), now: 1_110)
        XCTAssertEqual(commands(loaded), [.seek(to: 10), .play])
        XCTAssertFalse(engine.hasPendingApply)
    }

    func testAStateForAPlayerThatIsNotReadyIsAppliedOnceItIs() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        _ = engine.peersJoined(["A"], now: 100)
        let group = state(counter: 1, origin: "A", playing: false, position: 600, anchor: 100)

        let deferred = engine.handle(
            message(group), from: "A", snapshot: snapshot(position: 0, ready: false), now: 100.5
        )
        XCTAssertEqual(deferred, [])
        XCTAssertTrue(engine.hasPendingApply)
        XCTAssertNil(engine.requestedTitle, "The title is already in the player")

        let stillNotReady = engine.tick(snapshot: snapshot(position: 0, ready: false), now: 100.75)
        XCTAssertEqual(stillNotReady, [])
        XCTAssertTrue(engine.hasPendingApply)

        let applied = engine.tick(snapshot: snapshot(position: 0), now: 100.9)
        XCTAssertEqual(applied, [.apply(.seek(to: 600)), .apply(.pause)])
        XCTAssertFalse(engine.hasPendingApply)
    }

    func testATitleThePlayerShowedAndLeftIsAskedForAgain() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let first = engine.handle(
            message(state(counter: 1, origin: "A", position: 600, anchor: 100)), from: "A", snapshot: .idle, now: 100
        )
        XCTAssertEqual(loadedTitles(first), [movie])
        let applied = engine.tick(snapshot: snapshot(position: 0, playing: false), now: 101)
        XCTAssertEqual(commands(applied), [.seek(to: 601), .play])
        XCTAssertNil(engine.requestedTitle, "Shown, so no longer waited for")

        // The group goes to another title...
        let away = engine.handle(
            message(state(counter: 2, origin: "A", title: otherMovie, position: 0, anchor: 110)),
            from: "A", snapshot: snapshot(position: 610), now: 110
        )
        XCTAssertEqual(loadedTitles(away), [otherMovie])
        let onOther = engine.tick(snapshot: snapshot(title: otherMovie, position: 0, playing: false), now: 111)
        XCTAssertEqual(commands(onOther), [.seek(to: 1), .play])

        // ...and back to the first, which is asked for again.
        let back = engine.handle(
            message(state(counter: 3, origin: "A", position: 620, anchor: 120)),
            from: "A", snapshot: snapshot(title: otherMovie, position: 10), now: 120
        )
        XCTAssertEqual(loadedTitles(back), [movie])
    }

    func testForgetRequestedTitleAsksForTheGroupTitleAgainOnTheNextTick() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let first = engine.handle(
            message(state(counter: 3, origin: "A", position: 600, anchor: 100)), from: "A", snapshot: .idle, now: 100
        )
        XCTAssertEqual(loadedTitles(first), [movie])
        let waiting = engine.tick(snapshot: .idle, now: 101)
        XCTAssertEqual(loadedTitles(waiting), [])

        // The host couldn't load it yet: the library was locked, say.
        engine.forgetRequestedTitle()
        XCTAssertNil(engine.requestedTitle)
        XCTAssertTrue(engine.hasPendingApply)

        let asked = engine.tick(snapshot: .idle, now: 102)
        XCTAssertEqual(loadedTitles(asked), [movie])
        let after = engine.tick(snapshot: .idle, now: 103)
        XCTAssertEqual(loadedTitles(after), [])
    }

    func testMarkPendingApplyBringsAReloadedPlayerBackToTheGroup() {
        // The viewer switched version: the player reloads from the start.
        var engine = seededEngine(position: 0, now: 100)
        engine.markPendingApply()
        XCTAssertTrue(engine.hasPendingApply)

        let reloading = engine.tick(snapshot: snapshot(position: 0, playing: false, ready: false), now: 200)
        XCTAssertEqual(reloading, [])
        XCTAssertTrue(engine.hasPendingApply)

        let ready = engine.tick(snapshot: snapshot(position: 0, playing: false), now: 201)
        XCTAssertEqual(ready, [.apply(.seek(to: 101)), .apply(.play)])
        XCTAssertFalse(engine.hasPendingApply)
    }

    func testMarkPendingApplyWithoutAGroupStateDoesNothing() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        engine.markPendingApply()

        XCTAssertFalse(engine.hasPendingApply)
        let effects = engine.tick(snapshot: snapshot(position: 5), now: 101)
        XCTAssertEqual(effects, [])
    }

    // MARK: Re-anchoring on a better clock estimate

    func testAStateThatArrivedBeforeTheClockWasKnownIsReAnchoredByTheFirstPong() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 990)

        // "A" anchored at 1000 on its clock. With no estimate that reads as
        // 1000 here too, which is still to come, so playback seems to stand
        // at 50.
        let incoming = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        let applied = engine.handle(
            message(incoming), from: "A", snapshot: snapshot(position: 0, playing: false, canNudge: false), now: 992
        )
        XCTAssertEqual(commands(applied), [.seek(to: 50), .play])
        XCTAssertEqual(engine.groupState?.anchorTime, 1_000)

        // The first pong: "A" runs 10 s ahead, so the anchor was 990 here.
        let pong = PrismWireMessage(.pong(pingSentAt: 992, receivedAt: 1_002.25, repliedAt: 1_002.5))
        let onPong = engine.handle(pong, from: "A", snapshot: snapshot(position: 50.75, canNudge: false), now: 992.75)
        XCTAssertEqual(engine.groupState?.anchorTime, 990)
        // The 10 s correction is passed on, for anyone who took the state
        // from this device before it knew "A"'s clock.
        XCTAssertEqual(onPong, [.broadcast(message(try XCTUnwrap(engine.groupState)))])
        XCTAssertEqual(engine.expectedPosition(at: 994), 54)

        // Once the player has settled, the tick moves it to where the
        // group really is.
        let corrected = engine.tick(snapshot: snapshot(position: 52, canNudge: false), now: 994)
        XCTAssertEqual(commands(corrected), [.seek(to: 54)])
    }

    func testALaterPongOnlyMovesTheAnchorWhenItIsTheBestEstimate() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)
        let player = snapshot(position: 52)

        // A slow exchange says 12 s ahead...
        _ = engine.handle(
            PrismWireMessage(.pong(pingSentAt: 1_000, receivedAt: 1_013, repliedAt: 1_013)),
            from: "A", snapshot: player, now: 1_002
        )
        XCTAssertEqual(engine.groupState?.anchorTime, 988)

        // ...a quick one says 10 s, and is believed...
        _ = engine.handle(
            PrismWireMessage(.pong(pingSentAt: 1_003, receivedAt: 1_013.25, repliedAt: 1_013.25)),
            from: "A", snapshot: player, now: 1_003.5
        )
        XCTAssertEqual(engine.groupState?.anchorTime, 990)

        // ...and a slower one after it changes nothing.
        _ = engine.handle(
            PrismWireMessage(.pong(pingSentAt: 1_004, receivedAt: 1_020.5, repliedAt: 1_020.5)),
            from: "A", snapshot: player, now: 1_007
        )
        XCTAssertEqual(engine.groupState?.anchorTime, 990)
    }

    func testAPongFromAnotherPeerDoesNotMoveTheAnchor() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        let pong = PrismWireMessage(.pong(pingSentAt: 1_000, receivedAt: 1_010.25, repliedAt: 1_010.5))
        _ = engine.handle(pong, from: "C", snapshot: snapshot(position: 50.75), now: 1_000.75)

        XCTAssertEqual(engine.clock.offset(for: "C"), 10)
        XCTAssertEqual(engine.groupState?.anchorTime, 1_000)
    }

    func testAnUnusablePongDoesNotMoveTheAnchor() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        // A round trip of minutes says nothing about the clock.
        let pong = PrismWireMessage(.pong(pingSentAt: 900, receivedAt: 2_000, repliedAt: 2_000))
        _ = engine.handle(pong, from: "A", snapshot: snapshot(position: 51), now: 1_001)

        XCTAssertFalse(engine.clock.hasEstimate(for: "A"))
        XCTAssertEqual(engine.groupState?.anchorTime, 1_000)
    }

    func testAStateThisDeviceWroteIsNotReAnchored() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)
        // The viewer pauses here: the state is now on this device's clock.
        _ = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 60, playing: false), now: 1_010)

        let pong = PrismWireMessage(.pong(pingSentAt: 1_010, receivedAt: 1_020.25, repliedAt: 1_020.5))
        _ = engine.handle(pong, from: "A", snapshot: snapshot(position: 60, playing: false), now: 1_010.75)

        XCTAssertEqual(engine.clock.offset(for: "A"), 10)
        XCTAssertEqual(engine.groupState?.anchorTime, 1_010)
    }

    func testAStateIsNotReAnchoredOnceItsSenderHasLeft() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)
        engine.peerLeft("A")

        // "A" comes back and its clock is learned; the state stays as read.
        let pong = PrismWireMessage(.pong(pingSentAt: 1_010, receivedAt: 1_020.25, repliedAt: 1_020.5))
        _ = engine.handle(pong, from: "A", snapshot: snapshot(position: 60.75), now: 1_010.75)

        XCTAssertEqual(engine.clock.offset(for: "A"), 10)
        XCTAssertEqual(engine.groupState?.anchorTime, 1_000)
    }

    // MARK: Drift

    /// The group plays from 0 since 100, so at 200 it is at 100.
    private func playingEngine(rate: Double = 1) -> PrismSyncEngine {
        seededEngine(position: 0, rate: rate, now: 100)
    }

    func testDriftUnderTheIgnoredThresholdIsLeftAlone() {
        var engine = playingEngine()

        for position in [100, 100.3, 99.7, 100.39, 99.61] {
            let effects = engine.tick(snapshot: snapshot(position: position), now: 200)
            XCTAssertEqual(effects, [], "Drift of \(position - 100) s should be ignored")
        }
        XCTAssertFalse(engine.isNudging)
    }

    func testBufferingSuppressesDriftCorrection() {
        var engine = playingEngine()

        let buffering = engine.tick(snapshot: snapshot(position: 90, buffering: true), now: 200)
        XCTAssertEqual(buffering, [])
        XCTAssertFalse(engine.isNudging)

        // Once it plays again the drift is dealt with.
        let playing = engine.tick(snapshot: snapshot(position: 91), now: 201)
        XCTAssertEqual(playing, [.apply(.seek(to: 101))])
    }

    func testAPlayerAheadIsSlowedUntilItIsBackInStep() throws {
        var engine = playingEngine()

        // One second ahead.
        let started = engine.tick(snapshot: snapshot(position: 101), now: 200)
        let slowed = try XCTUnwrap(onlyRateChange(started))
        XCTAssertEqual(slowed, 0.95, accuracy: 1e-9)
        XCTAssertTrue(engine.isNudging)

        // Still half a second ahead: the nudge carries on untouched.
        let during = engine.tick(snapshot: snapshot(position: 101.5, rate: 0.95), now: 201)
        XCTAssertEqual(during, [])
        XCTAssertTrue(engine.isNudging)

        // Within 0.15 s: back to the group's speed.
        let settled = engine.tick(snapshot: snapshot(position: 102.1, rate: 0.95), now: 202)
        XCTAssertEqual(settled, [.apply(.setRate(1))])
        XCTAssertFalse(engine.isNudging)

        let after = engine.tick(snapshot: snapshot(position: 103.1), now: 203)
        XCTAssertEqual(after, [])
    }

    func testAPlayerBehindIsSpedUpUntilItIsBackInStep() throws {
        var engine = playingEngine()

        let started = engine.tick(snapshot: snapshot(position: 99), now: 200)
        let hurried = try XCTUnwrap(onlyRateChange(started))
        XCTAssertEqual(hurried, 1.05, accuracy: 1e-9)
        XCTAssertTrue(engine.isNudging)

        let during = engine.tick(snapshot: snapshot(position: 100.5, rate: 1.05), now: 201)
        XCTAssertEqual(during, [])

        let settled = engine.tick(snapshot: snapshot(position: 101.9, rate: 1.05), now: 202)
        XCTAssertEqual(settled, [.apply(.setRate(1))])
        XCTAssertFalse(engine.isNudging)
    }

    func testANudgeIsAFractionOfTheGroupSpeed() throws {
        // At double speed the group is at 200 by 200.
        var ahead = playingEngine(rate: 2)
        let aheadEffects = ahead.tick(snapshot: snapshot(position: 201, rate: 2), now: 200)
        let slowed = try XCTUnwrap(onlyRateChange(aheadEffects))
        XCTAssertEqual(slowed, 1.9, accuracy: 1e-9)

        var behind = playingEngine(rate: 2)
        let behindEffects = behind.tick(snapshot: snapshot(position: 199, rate: 2), now: 200)
        let hurried = try XCTUnwrap(onlyRateChange(behindEffects))
        XCTAssertEqual(hurried, 2.1, accuracy: 1e-9)

        // And it ends on the group's speed, not on 1.
        let settled = behind.tick(snapshot: snapshot(position: 202, rate: 2.1), now: 201)
        XCTAssertEqual(settled, [.apply(.setRate(2))])
    }

    func testTheNudgeFactorIsConfigurable() throws {
        var configuration = PrismSyncEngine.Configuration()
        configuration.nudgeFactor = 0.25
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: true, configuration: configuration)
        _ = engine.start(now: 100)
        _ = engine.tick(snapshot: snapshot(position: 0), now: 100)

        let effects = engine.tick(snapshot: snapshot(position: 101), now: 200)

        let slowed = try XCTUnwrap(onlyRateChange(effects))
        XCTAssertEqual(slowed, 0.75, accuracy: 1e-9)
    }

    func testDriftAcrossTheWholeNudgeRangeStartsANudge() {
        for drift in [0.5, 1, 2, 2.4, -0.5, -1, -2, -2.4] {
            var engine = playingEngine()
            let effects = engine.tick(snapshot: snapshot(position: 100 + drift), now: 200)
            let applied = commands(effects)
            guard effects.count == 1, applied.count == 1, case .setRate(_)? = applied.first else {
                XCTFail("Drift of \(drift) s should be nudged, got \(effects)")
                continue
            }
            XCTAssertTrue(engine.isNudging)
        }
    }

    func testDriftOverTheSeekThresholdSeeks() {
        var ahead = playingEngine()
        let back = ahead.tick(snapshot: snapshot(position: 110), now: 200)
        XCTAssertEqual(back, [.apply(.seek(to: 100))])
        XCTAssertFalse(ahead.isNudging)

        var behind = playingEngine()
        let forward = behind.tick(snapshot: snapshot(position: 97), now: 200)
        XCTAssertEqual(forward, [.apply(.seek(to: 100))])
        XCTAssertFalse(behind.isNudging)
    }

    func testWithoutRateNudgingModerateDriftSeeks() {
        // Over AirPlay, say, a speed change isn't available.
        var engine = playingEngine()

        let effects = engine.tick(snapshot: snapshot(position: 101, canNudge: false), now: 200)

        XCTAssertEqual(effects, [.apply(.seek(to: 100))])
        XCTAssertFalse(engine.isNudging)
    }

    func testWithoutRateNudgingSmallDriftIsStillIgnored() {
        var engine = playingEngine()

        let effects = engine.tick(snapshot: snapshot(position: 100.3, canNudge: false), now: 200)

        XCTAssertEqual(effects, [])
    }

    func testTheNudgeSpeedIsRemembered() throws {
        var engine = playingEngine()
        XCTAssertNil(engine.nudgeRate)

        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)
        XCTAssertEqual(try XCTUnwrap(engine.nudgeRate), 0.95, accuracy: 1e-9)

        _ = engine.tick(snapshot: snapshot(position: 102.1, rate: 0.95), now: 202)
        XCTAssertNil(engine.nudgeRate)
    }

    func testANudgeTurnsAroundWhenTheDriftChangesSides() throws {
        var engine = playingEngine()
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)

        // It overshot: a second later the player is a second behind.
        let effects = engine.tick(snapshot: snapshot(position: 100, rate: 0.95), now: 201)

        let rate = try XCTUnwrap(onlyRateChange(effects))
        XCTAssertEqual(rate, 1.05, accuracy: 1e-9)
        XCTAssertTrue(engine.isNudging)
    }

    func testANudgeIsReappliedWhenSomethingPutTheSpeedBack() throws {
        var engine = playingEngine()
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)

        // Still ahead, but the player is back at the group's speed, as
        // after a reload.
        let effects = engine.tick(snapshot: snapshot(position: 102, rate: 1), now: 201)
        let rate = try XCTUnwrap(onlyRateChange(effects))
        XCTAssertEqual(rate, 0.95, accuracy: 1e-9)

        // And it is left alone once it holds.
        let holding = engine.tick(snapshot: snapshot(position: 102.9, rate: 0.95), now: 202)
        XCTAssertEqual(holding, [])
        XCTAssertTrue(engine.isNudging)
    }

    func testANudgeEndsWithASeekWhenTheSpeedCanNoLongerBeChanged() {
        var engine = playingEngine()
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)

        // An AirPlay hand-off, say, with the player still half a second ahead.
        let effects = engine.tick(snapshot: snapshot(position: 101.5, rate: 0.95, canNudge: false), now: 201)

        XCTAssertEqual(effects, [.apply(.setRate(1)), .apply(.seek(to: 101))])
        XCTAssertFalse(engine.isNudging)
    }

    func testANudgeEndsWithoutASeekWhenTheSpeedCanNoLongerBeChangedAndTheDriftIsSmall() {
        var engine = playingEngine()
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)

        let effects = engine.tick(snapshot: snapshot(position: 101.25, rate: 0.95, canNudge: false), now: 201)

        XCTAssertEqual(effects, [.apply(.setRate(1))])
        XCTAssertFalse(engine.isNudging)
    }

    func testANudgeThatFallsOutOfRangeEndsWithASeek() {
        var engine = playingEngine()
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)
        XCTAssertTrue(engine.isNudging)

        // The player jumped: 9 s ahead of the group's 101.
        let effects = engine.tick(snapshot: snapshot(position: 110, rate: 0.95), now: 201)

        XCTAssertEqual(effects, [.apply(.setRate(1)), .apply(.seek(to: 101))])
        XCTAssertFalse(engine.isNudging)
    }

    func testTheSettleIntervalAfterASeekSuppressesCorrection() {
        var engine = playingEngine()
        let first = engine.tick(snapshot: snapshot(position: 110), now: 200)
        XCTAssertEqual(first, [.apply(.seek(to: 100))])

        // The player hasn't caught up with the seek yet.
        let settling = engine.tick(snapshot: snapshot(position: 111), now: 201)
        XCTAssertEqual(settling, [])
        let stillSettling = engine.tick(snapshot: snapshot(position: 111.4), now: 201.4)
        XCTAssertEqual(stillSettling, [])

        // 1.5 s on, a player that is still off gets corrected again.
        let settled = engine.tick(snapshot: snapshot(position: 111.5), now: 201.5)
        XCTAssertEqual(settled, [.apply(.seek(to: 101.5))])
    }

    func testTheSettleIntervalAfterSeedingSuppressesCorrection() {
        var engine = playingEngine()

        let settling = engine.tick(snapshot: snapshot(position: 50), now: 101)
        XCTAssertEqual(settling, [])

        let settled = engine.tick(snapshot: snapshot(position: 50), now: 101.5)
        XCTAssertEqual(settled, [.apply(.seek(to: 1.5))])
    }

    func testTheSettleIntervalAfterApplyingAGroupStateSuppressesCorrection() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let group = state(counter: 1, origin: "A", position: 600, anchor: 100)
        let applied = engine.handle(
            message(group), from: "A", snapshot: snapshot(position: 0, playing: false), now: 100
        )
        XCTAssertEqual(commands(applied), [.seek(to: 600), .play])

        // The seek hasn't landed: the player still reports a far position.
        let settling = engine.tick(snapshot: snapshot(position: 620), now: 101)
        XCTAssertEqual(commands(settling), [])

        let settled = engine.tick(snapshot: snapshot(position: 620), now: 101.5)
        XCTAssertEqual(commands(settled), [.seek(to: 601.5)])
    }

    func testTheSettleIntervalAfterALocalSeekSuppressesCorrection() {
        var engine = playingEngine()
        _ = engine.handleLocalIntent(.seek(to: 500), snapshot: snapshot(position: 500), now: 200)

        // The player reports its old position for a moment after the seek.
        let settling = engine.tick(snapshot: snapshot(position: 101), now: 201)
        XCTAssertEqual(settling, [])

        let settled = engine.tick(snapshot: snapshot(position: 501.5), now: 201.5)
        XCTAssertEqual(settled, [])
    }

    // MARK: Held by a call or lost headphones

    /// "B" in step with a group that has played `movie` from 0 since 100.
    private func engineInAPlayingGroup() -> PrismSyncEngine {
        joinedEngine(group: state(counter: 1, origin: "A", position: 0, anchor: 100), now: 100)
    }

    func testAHeldPlayerIsNotStartedByThePlayingGroupDuringOrAfterTheHold() {
        var engine = engineInAPlayingGroup()
        // Paused here for a call: the group isn't told and nothing is applied.
        for now in [110.0, 111, 112] {
            let effects = engine.tick(snapshot: snapshot(position: 10, playing: false, held: true), now: now)
            XCTAssertEqual(commands(effects), [], "\(now)")
            XCTAssertEqual(broadcastStates(effects), [], "\(now)")
            XCTAssertEqual(loadedTitles(effects), [], "\(now)")
        }
        XCTAssertEqual(engine.groupState?.isPlaying, true)

        // The hold clears with the player still paused: the group doesn't
        // start it, at the next tick or any later one.
        for now in [113.0, 114, 120, 180] {
            let effects = engine.tick(snapshot: snapshot(position: 10, playing: false), now: now)
            XCTAssertEqual(commands(effects), [], "\(now)")
            XCTAssertEqual(broadcastStates(effects), [], "\(now)")
        }
        XCTAssertFalse(engine.hasPendingApply)
        XCTAssertEqual(engine.groupState?.isPlaying, true)
    }

    func testAGroupStateArrivingDuringAHoldAppliesItsSpeedOnlyAndLeavesNothingPending() {
        var engine = engineInAPlayingGroup()
        let held = snapshot(position: 10, playing: false, held: true)
        // Someone seeks and changes the speed while this device is on a call.
        let seek = state(counter: 2, origin: "A", position: 500, anchor: 111, rate: 1.5)
        let effects = engine.handle(message(seek), from: "A", snapshot: held, now: 111)
        XCTAssertEqual(commands(effects), [.setRate(1.5)], "No seek and no play")
        XCTAssertFalse(engine.hasPendingApply)

        let heldAtSpeed = snapshot(position: 10, playing: false, rate: 1.5, held: true)
        XCTAssertEqual(commands(engine.tick(snapshot: heldAtSpeed, now: 112)), [])
        // A state at the speed the player already has applies nothing.
        let again = state(counter: 3, origin: "A", position: 700, anchor: 113, rate: 1.5)
        XCTAssertEqual(commands(engine.handle(message(again), from: "A", snapshot: heldAtSpeed, now: 113)), [])

        // The hold clears: still paused, and nothing was kept for later.
        for now in [114.0, 115, 130] {
            let effects = engine.tick(snapshot: snapshot(position: 10, playing: false, rate: 1.5), now: now)
            XCTAssertEqual(commands(effects), [], "\(now)")
        }
    }

    func testAnApplyPendingWhenTheHoldBeginsIsDropped() {
        var engine = engineInAPlayingGroup()
        // The group's state was waiting on the player (a load, say) when the
        // call came in.
        engine.markPendingApply()
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 10, playing: false, held: true), now: 110)), [])
        XCTAssertFalse(engine.hasPendingApply)
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 10, playing: false), now: 111)), [])
    }

    func testAHeldPlayerFollowsAGroupPauseAndStaysPausedOnceTheHoldClears() {
        var engine = engineInAPlayingGroup()
        let pause = state(counter: 2, origin: "A", playing: false, position: 50, anchor: 111)
        let effects = engine.handle(
            message(pause), from: "A", snapshot: snapshot(position: 10, playing: false, held: true), now: 111
        )
        XCTAssertEqual(commands(effects), [.seek(to: 50)])
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 50, playing: false, held: true), now: 112)), [])

        // The hold clears with the group still paused: nothing plays.
        for now in [113.0, 114, 120] {
            XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 50, playing: false), now: now)), [], "\(now)")
        }
    }

    func testAHeldPlayerStillLoadsTheGroupsNextTitle() {
        var engine = engineInAPlayingGroup()
        let next = state(counter: 2, origin: "A", title: otherMovie, position: 0, anchor: 111)
        let effects = engine.handle(
            message(next), from: "A", snapshot: snapshot(position: 10, playing: false, held: true), now: 111
        )
        XCTAssertEqual(loadedTitles(effects), [otherMovie])
    }

    func testAHoldDoesNotLoadTheGroupsTitleOverSomethingElse() {
        var engine = engineInAPlayingGroup()
        // The viewer left the group's title for something of their own.
        let own = snapshot(title: otherMovie, position: 10, playing: false, held: true)
        let effects = engine.tick(snapshot: own, now: 110)
        XCTAssertEqual(loadedTitles(effects), [])
        XCTAssertEqual(commands(effects), [])
        let after = engine.tick(snapshot: snapshot(title: otherMovie, position: 10, playing: false), now: 111)
        XCTAssertEqual(loadedTitles(after), [])
        XCTAssertEqual(commands(after), [])
    }

    func testPlayAfterAHoldSendsNothingAndDriftCorrectionSeeksToTheGroup() {
        var engine = engineInAPlayingGroup()
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 10, playing: false, held: true), now: 110)), [])
        // The viewer presses Play: the hold is gone and the player plays.
        let playing = snapshot(position: 10, playing: true)
        let intent = engine.handleLocalIntent(.play, snapshot: playing, now: 115)
        XCTAssertEqual(broadcastStates(intent), [], "The group was playing all along")
        XCTAssertEqual(commands(intent), [.seek(to: 15)], "The player joins the group where it is now")
        // That seek is given the usual time to land before drift correction.
        XCTAssertEqual(commands(engine.tick(snapshot: playing, now: 116)), [])
        // A player that still hasn't moved by then is corrected as before.
        XCTAssertEqual(commands(engine.tick(snapshot: playing, now: 117)), [.seek(to: 17)])
    }

    func testAPlayerBackInStepNoLongerCountsAsBehind() {
        // Held while the group played, then resumed by a Silo administrator
        // (no Play from the viewer) and brought into step.
        var engine = engineInAPlayingGroup()
        _ = engine.tick(snapshot: snapshot(position: 10, playing: false, held: true), now: 110)
        XCTAssertTrue(engine.positionIsBehindGroup)
        _ = engine.tick(snapshot: snapshot(position: 20, playing: true), now: 120)
        XCTAssertFalse(engine.positionIsBehindGroup)
        // So its own position counts again.
        XCTAssertEqual(engine.handleLocalIntent(.play, snapshot: snapshot(position: 20, playing: true), now: 121), [])
    }

    /// "B" in a group that has played `movie` from 100 s since 100, so the
    /// group is at 160 s at 160.
    private func engineInAGroupPlayingFrom100() -> PrismSyncEngine {
        joinedEngine(group: state(counter: 1, origin: "A", position: 100, anchor: 100), now: 100)
    }

    func testASpeedChangeWhileHeldKeepsTheGroupsPosition() throws {
        var engine = engineInAGroupPlayingFrom100()
        // Held at 100 s for a minute while the group played on.
        let held = snapshot(position: 100, playing: false, rate: 1.5, held: true)
        let sent = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.rate(1.5), snapshot: held, now: 160)).first)
        XCTAssertEqual(sent.position, 160, accuracy: 0.001, "Not the held player's own 100 s")
        XCTAssertEqual(sent.rate, 1.5)
        XCTAssertTrue(sent.isPlaying)
        XCTAssertEqual(sent.anchorTime, 160)
    }

    func testAPauseWhileHeldKeepsTheGroupsPosition() throws {
        var engine = engineInAGroupPlayingFrom100()
        let held = snapshot(position: 100, playing: false, held: true)
        let sent = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: held, now: 160)).first)
        XCTAssertEqual(sent.position, 160, accuracy: 0.001, "Not the held player's own 100 s")
        XCTAssertFalse(sent.isPlaying)
        XCTAssertEqual(sent.anchorTime, 160)
    }

    func testAPauseAndThenASpeedChangeWhileHeldKeepTheGroupsPosition() throws {
        // The held player stays at 100 s after its pause stops the group at
        // 160 s, so the speed change after it must not rewind everyone.
        var engine = engineInAGroupPlayingFrom100()
        let held = snapshot(position: 100, playing: false, held: true)
        let paused = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: held, now: 160)).first)
        XCTAssertEqual(paused.position, 160, accuracy: 0.001)
        let sped = try XCTUnwrap(
            broadcastStates(engine.handleLocalIntent(.rate(1.5), snapshot: held, now: 170)).first
        )
        XCTAssertEqual(sped.position, 160, accuracy: 0.001, "The paused group's position, not the held player's 100 s")
        XCTAssertFalse(sped.isPlaying)
        XCTAssertEqual(sped.rate, 1.5)
    }

    func testAReloadOfTheSameTitleKeepsAPlayerBehindTheGroup() throws {
        // Held at 100 s while the group played on, then the group paused at
        // 160 s; a reload of the same title shows no title for a moment.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false, held: true), now: 150)
        XCTAssertTrue(engine.positionIsBehindGroup)
        let reloading = snapshot(title: nil, position: 0, playing: false)
        _ = engine.handle(
            message(state(counter: 2, origin: "A", playing: false, position: 160, anchor: 160)),
            from: "A", snapshot: reloading, now: 160
        )
        XCTAssertTrue(engine.positionIsBehindGroup, "No title is the same title reloading")
        let resumed = try XCTUnwrap(
            broadcastStates(engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 170)).first
        )
        XCTAssertEqual(resumed.position, 160, accuracy: 0.001, "Not the player's old 100 s")
    }

    func testAHoldThatBeginsDropsAGroupPlayStillWaiting() {
        // The group plays; this player isn't ready on its title yet, so the
        // group's Play waits to be applied.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.handle(
            message(state(counter: 2, origin: "A", position: 110, anchor: 110)),
            from: "A", snapshot: snapshot(position: 100, playing: false, ready: false), now: 110
        )
        XCTAssertTrue(engine.hasPendingApply)
        // A call that begins and ends before the next tick.
        engine.holdBegan(snapshot: snapshot(position: 100, playing: false, held: true))
        XCTAssertFalse(engine.hasPendingApply)
        let effects = engine.tick(snapshot: snapshot(position: 100, playing: false), now: 111)
        XCTAssertFalse(commands(effects).contains(.play), "Nothing plays after the call by itself")
    }

    func testAGroupTitleLoadedDuringACallStaysPausedIfTheCallEndsBeforeItsPicture() throws {
        // The group moves to another title and plays while this device is
        // held for a call, so the title opens paused here.
        var engine = engineInAGroupPlayingFrom100()
        let effects = engine.handle(
            message(state(counter: 2, origin: "A", title: Self.otherMovie, position: 0, anchor: 120)),
            from: "A", snapshot: snapshot(position: 120, playing: false, held: true), now: 120
        )
        XCTAssertEqual(loadedTitles(effects), [Self.otherMovie])
        XCTAssertTrue(engine.groupPlayHeld)

        // The call ends before the title's first picture; then it opens.
        let opened = snapshot(title: Self.otherMovie, position: 0, playing: false)
        for now in [125.0, 126, 127] {
            XCTAssertFalse(commands(engine.tick(snapshot: opened, now: now)).contains(.play), "\(now)")
        }
        // The first picture's reapply.
        engine.markPendingApply()
        XCTAssertFalse(commands(engine.tick(snapshot: opened, now: 128)).contains(.play))

        // The viewer's own Play ends it; the group already plays, so nothing is sent.
        _ = engine.handleLocalIntent(.play, snapshot: opened, now: 129)
        XCTAssertFalse(engine.groupPlayHeld)
    }

    func testANewGroupStateAfterTheCallIsAppliedToATitleLoadedDuringIt() throws {
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.handle(
            message(state(counter: 2, origin: "A", title: Self.otherMovie, position: 0, anchor: 120)),
            from: "A", snapshot: snapshot(position: 120, playing: false, held: true), now: 120
        )
        let opened = snapshot(title: Self.otherMovie, position: 0, playing: false)
        _ = engine.tick(snapshot: opened, now: 125)
        // Someone in the group seeks after the call: a new group action.
        let effects = engine.handle(
            message(state(counter: 3, origin: "A", title: Self.otherMovie, position: 30, anchor: 130)),
            from: "A", snapshot: opened, now: 130
        )
        XCTAssertFalse(engine.groupPlayHeld)
        XCTAssertTrue(commands(effects).contains(.play), "A group action after the call is applied")
    }

    func testAGroupTitleAskedForJustBeforeACallStaysPausedAfterIt() throws {
        // The group moves to another title and plays. This device asks its
        // player for the title, which still shows the old one.
        var engine = engineInAGroupPlayingFrom100()
        let old = snapshot(position: 120, playing: false)
        let asked = engine.handle(
            message(state(counter: 2, origin: "A", title: Self.otherMovie, position: 0, anchor: 120)),
            from: "A", snapshot: old, now: 120
        )
        XCTAssertEqual(loadedTitles(asked), [Self.otherMovie])
        XCTAssertTrue(engine.hasPendingApply)
        XCTAssertFalse(engine.groupPlayHeld)

        // A call begins before the title has reached the player, and ends
        // before the next tick, so no tick ever sees the player held.
        engine.holdBegan(snapshot: snapshot(position: 120, playing: false, held: true))
        XCTAssertTrue(engine.groupPlayHeld, "The group's Play from before the call isn't kept for after it")
        XCTAssertTrue(engine.hasPendingApply, "The title's load stays pending so it can finish")

        // The title opens after the call, and its first picture reapplies.
        let opened = snapshot(title: Self.otherMovie, position: 0, playing: false)
        engine.markPendingApply()
        for now in [121.0, 122, 123] {
            XCTAssertFalse(commands(engine.tick(snapshot: opened, now: now)).contains(.play), "\(now)")
        }
        // A new state from the group plays it.
        let effects = engine.handle(
            message(state(counter: 3, origin: "A", title: Self.otherMovie, position: 5, anchor: 125)),
            from: "A", snapshot: opened, now: 125
        )
        XCTAssertTrue(commands(effects).contains(.play))
    }

    func testAReloadsFirstPictureAfterACallDoesNotApplyTheGroupsPlay() {
        // Paused here by the viewer while the group plays on, then a call
        // that holds the paused player only until it ends.
        var engine = engineInAGroupPlayingFrom100()
        engine.holdBegan(snapshot: snapshot(position: 150, playing: false, held: true))
        XCTAssertTrue(engine.groupPlayHeld)
        let paused = snapshot(position: 150, playing: false)
        XCTAssertEqual(commands(engine.tick(snapshot: paused, now: 160)), [])

        // The same title reloads (another version, a recovery) and reaches
        // its first picture after the call: the reapply plays nothing.
        engine.markPendingApply()
        XCTAssertEqual(commands(engine.tick(snapshot: paused, now: 161)), [])
        XCTAssertFalse(engine.hasPendingApply)
        engine.markPendingApply()
        XCTAssertEqual(commands(engine.tick(snapshot: paused, now: 162)), [])

        // The viewer's Play here joins the group at its position.
        let effects = engine.handleLocalIntent(.play, snapshot: paused, now: 163)
        XCTAssertFalse(engine.groupPlayHeld)
        XCTAssertEqual(commands(effects), [.seek(to: 163)])
    }

    func testAPlayerSeenPlayingAfterTheHoldTakesTheGroupsStateAgain() {
        // The viewer's Play in the Picture in Picture window ends the hold
        // without telling the group.
        var engine = engineInAGroupPlayingFrom100()
        engine.holdBegan(snapshot: snapshot(position: 150, playing: false, held: true))
        XCTAssertTrue(engine.groupPlayHeld)
        _ = engine.tick(snapshot: snapshot(title: otherMovie, playing: true), now: 158)
        XCTAssertTrue(engine.groupPlayHeld, "The previous title is still playing")
        _ = engine.tick(snapshot: snapshot(position: 160, playing: true, ready: false), now: 159)
        XCTAssertTrue(engine.groupPlayHeld, "The current title hasn't started")
        _ = engine.tick(snapshot: snapshot(position: 160, playing: true), now: 160)
        XCTAssertFalse(engine.groupPlayHeld)
    }

    func testAnActionThatChangesNothingKeepsTheGroupsPlayUnapplied() throws {
        // The group's title loads here during a call.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.handle(
            message(state(counter: 2, origin: "A", title: Self.otherMovie, position: 0, anchor: 120)),
            from: "A", snapshot: snapshot(position: 120, playing: false, held: true), now: 120
        )
        XCTAssertTrue(engine.groupPlayHeld)
        // After the call the viewer seeks in the old title, which means
        // nothing to the group, and changes the speed to what it already is.
        let old = snapshot(position: 120, playing: false)
        XCTAssertEqual(engine.handleLocalIntent(.seek(to: 60), snapshot: old, now: 125), [])
        XCTAssertEqual(engine.handleLocalIntent(.rate(1), snapshot: old, now: 125), [])
        XCTAssertTrue(engine.groupPlayHeld, "Neither is the viewer's Play, and neither changed the group's state")
        let opened = snapshot(title: Self.otherMovie, position: 0, playing: false)
        engine.markPendingApply()
        XCTAssertFalse(commands(engine.tick(snapshot: opened, now: 126)).contains(.play))

        // An action that does change the group's state ends it.
        let sent = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.seek(to: 40), snapshot: opened, now: 127)).first)
        XCTAssertEqual(sent.position, 40)
        XCTAssertFalse(engine.groupPlayHeld)
    }

    func testDriftCorrectionLeavesAHeldPlayerAlone() {
        // A skip in the Picture in Picture window can still be landing, so
        // the model reads playing, when the hold begins.
        var engine = engineInAGroupPlayingFrom100()
        for second in 0..<5 {
            let now = 160 + Double(second) * 2
            let held = snapshot(position: now + 6, playing: true, held: true)
            XCTAssertEqual(commands(engine.tick(snapshot: held, now: now)), [], "Corrected at \(now)")
        }
        // The same player, not held, is corrected.
        var unheld = engineInAGroupPlayingFrom100()
        XCTAssertFalse(commands(unheld.tick(snapshot: snapshot(position: 166, playing: true), now: 160)).isEmpty)
    }

    func testPlayAfterAPauseFromAHeldPlayerResumesFromTheGroupsPosition() throws {
        // Held at 100 s while the group reached 160 s. The viewer's Pause
        // stops the group at 160 s, and the player itself stays at 100 s,
        // so its Play mustn't rewind everyone to 100 s.
        var engine = engineInAGroupPlayingFrom100()
        let held = snapshot(position: 100, playing: false, held: true)
        let paused = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: held, now: 160)).first)
        XCTAssertEqual(paused.position, 160, accuracy: 0.001)
        XCTAssertTrue(engine.positionIsBehindGroup)

        // The Play has already ended the hold by the time Prism hears of it.
        let released = snapshot(position: 100, playing: false)
        let effects = engine.handleLocalIntent(.play, snapshot: released, now: 175)
        let resumed = try XCTUnwrap(broadcastStates(effects).first)
        XCTAssertEqual(resumed.position, 160, accuracy: 0.001, "The group's pause position, not the player's 100 s")
        XCTAssertTrue(resumed.isPlaying)
        XCTAssertEqual(commands(effects), [.seek(to: 160)], "The player itself joins the group there")
        XCTAssertTrue(engine.positionIsBehindGroup, "Until the player is seen there")

        // Once it is seen in step, the player's own position counts again.
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 162, playing: true), now: 177)), [])
        XCTAssertFalse(engine.positionIsBehindGroup)
        let pausedAgain = try XCTUnwrap(
            broadcastStates(engine.handleLocalIntent(.pause, snapshot: snapshot(position: 167, playing: true), now: 185)).first
        )
        XCTAssertEqual(pausedAgain.position, 167, accuracy: 0.001, "Not the group's 170 s")
    }

    func testPlayAfterASpeedChangeFromAHeldPlayerOnAPausedGroupResumesFromTheGroupsPosition() throws {
        var engine = engineInAGroupPlayingFrom100()
        // Paused here at 120 s, with the group: the positions agree.
        _ = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 120, playing: true), now: 120)
        XCTAssertFalse(engine.positionIsBehindGroup)

        // A speed change while held is sent at the group's 120 s, though the
        // snapshot reads 90 s (the held player was moved back, say).
        let sped = try XCTUnwrap(broadcastStates(
            engine.handleLocalIntent(.rate(1.5), snapshot: snapshot(position: 90, playing: false, held: true), now: 130)
        ).first)
        XCTAssertEqual(sped.position, 120, accuracy: 0.001)
        XCTAssertTrue(engine.positionIsBehindGroup)

        let effects = engine.handleLocalIntent(.play, snapshot: snapshot(position: 90, playing: false), now: 140)
        let resumed = try XCTUnwrap(broadcastStates(effects).first)
        XCTAssertEqual(resumed.position, 120, accuracy: 0.001, "The paused group's position, not the player's 90 s")
        XCTAssertEqual(commands(effects), [.seek(to: 120)])
    }

    func testPlayAfterAHoldWhileTheGroupPlayedJoinsTheGroupWithoutSendingAnything() throws {
        var engine = engineInAGroupPlayingFrom100()
        // Held at 100 s for a while as the group plays on.
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false, held: true), now: 150)
        XCTAssertTrue(engine.positionIsBehindGroup)

        let effects = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 160)
        XCTAssertEqual(broadcastStates(effects), [], "The group already plays")
        XCTAssertEqual(commands(effects), [.seek(to: 160)], "The player joins the group where it is now")
        XCTAssertTrue(engine.positionIsBehindGroup, "Until the player is seen there")
        // The seek lands and the player is seen in step.
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 162, playing: true), now: 162)), [])
        XCTAssertFalse(engine.positionIsBehindGroup)
    }

    // MARK: A Play whose seek to the group doesn't land

    func testAPauseAfterAPlayWhoseSeekNeverLandedKeepsTheGroupsPosition() throws {
        // Held at 100 s while the group reached 160 s. The viewer's Play
        // asks the player to join the group there, but the seek doesn't take
        // effect (the stream is reloading, say), so the player is still
        // near 100 s when the viewer pauses.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false, held: true), now: 150)
        let play = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 160)
        XCTAssertEqual(commands(play), [.seek(to: 160)])
        XCTAssertEqual(broadcastStates(play), [])
        XCTAssertTrue(engine.positionIsBehindGroup, "The Play alone doesn't put the player in step")

        let stale = snapshot(position: 101, playing: true)
        let paused = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: stale, now: 161)).first)
        XCTAssertEqual(paused.position, 161, accuracy: 0.001, "The group's position, not the player's 101 s")
        XCTAssertFalse(paused.isPlaying)
        XCTAssertTrue(engine.positionIsBehindGroup)

        // A tick that still finds the player elsewhere changes nothing, and
        // the next Play resumes the group from its own position and moves
        // the player there again.
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 101, playing: false), now: 165)), [])
        XCTAssertTrue(engine.positionIsBehindGroup)
        let again = engine.handleLocalIntent(.play, snapshot: snapshot(position: 101, playing: false), now: 170)
        let resumed = try XCTUnwrap(broadcastStates(again).first)
        XCTAssertEqual(resumed.position, 161, accuracy: 0.001)
        XCTAssertEqual(commands(again), [.seek(to: 161)])
    }

    func testASpeedChangeAfterAPlayWhoseSeekNeverLandedKeepsTheGroupsPosition() throws {
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false, held: true), now: 150)
        _ = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 160)

        let stale = snapshot(position: 101, playing: true, rate: 1.5)
        let sped = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.rate(1.5), snapshot: stale, now: 161)).first)
        XCTAssertEqual(sped.position, 161, accuracy: 0.001, "The group's position, not the player's 101 s")
        XCTAssertEqual(sped.rate, 1.5)
    }

    func testAPauseAfterAPlayOnAPausedGroupWhoseSeekNeverLandedKeepsTheGroupsPosition() throws {
        // The viewer paused the group from the held player, at the group's
        // 160 s, then played: the group resumes from 160 s and the player
        // is asked to seek there. It hasn't when the next Pause comes.
        var engine = engineInAGroupPlayingFrom100()
        let held = snapshot(position: 100, playing: false, held: true)
        _ = engine.handleLocalIntent(.pause, snapshot: held, now: 160)
        let play = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 175)
        XCTAssertEqual(commands(play), [.seek(to: 160)])
        XCTAssertTrue(engine.positionIsBehindGroup)

        let stale = snapshot(position: 102, playing: true)
        let paused = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: stale, now: 177)).first)
        XCTAssertEqual(paused.position, 162, accuracy: 0.001, "Not the player's 102 s")
    }

    // MARK: The group's state applied before the Play's seek lands

    /// Held at 100 s while the group reached 160 s, then the viewer's Play:
    /// the player has been asked to join the group and is still near 100 s.
    private func engineWhosePlaySeekHasNotLanded() -> PrismSyncEngine {
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false, held: true), now: 150)
        _ = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 160)
        return engine
    }

    func testAPauseAfterAGroupStateArrivedBeforeThePlaysSeekLandedKeepsTheGroupsPosition() throws {
        var engine = engineWhosePlaySeekHasNotLanded()
        // Someone else skips ahead before the seek lands. Applying it only
        // asks the player for another seek.
        let skipped = state(counter: 2, origin: "A", position: 300, anchor: 161)
        let applied = engine.handle(message(skipped), from: "A", snapshot: snapshot(position: 101, playing: true), now: 161)
        XCTAssertEqual(commands(applied), [.seek(to: 300)])
        XCTAssertTrue(engine.positionIsBehindGroup, "Asking for a seek doesn't put the player in step")

        // That seek doesn't land either (the stream is reloading, say), and
        // the viewer pauses with the player still near 100 s.
        let stale = snapshot(position: 102, playing: true)
        let paused = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: stale, now: 162)).first)
        XCTAssertEqual(paused.position, 301, accuracy: 0.001, "The group's position, not the player's 102 s")
        XCTAssertFalse(paused.isPlaying)
        XCTAssertTrue(engine.positionIsBehindGroup)
    }

    func testASpeedChangeAfterAGroupStateArrivedBeforeThePlaysSeekLandedKeepsTheGroupsPosition() throws {
        var engine = engineWhosePlaySeekHasNotLanded()
        let skipped = state(counter: 2, origin: "A", position: 300, anchor: 161)
        _ = engine.handle(message(skipped), from: "A", snapshot: snapshot(position: 101, playing: true), now: 161)

        let stale = snapshot(position: 102, playing: true, rate: 1.5)
        let sped = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.rate(1.5), snapshot: stale, now: 162)).first)
        XCTAssertEqual(sped.position, 301, accuracy: 0.001, "The group's position, not the player's 102 s")
        XCTAssertEqual(sped.rate, 1.5)
    }

    func testAPauseAfterAReapplyBeforeThePlaysSeekLandedKeepsTheGroupsPosition() throws {
        var engine = engineWhosePlaySeekHasNotLanded()
        // The player's first picture after a reload asks for the group's
        // state again, and the next tick applies it.
        engine.markPendingApply()
        let reapplied = engine.tick(snapshot: snapshot(position: 101, playing: true), now: 161)
        XCTAssertEqual(commands(reapplied), [.seek(to: 161)])
        XCTAssertFalse(engine.hasPendingApply)
        XCTAssertTrue(engine.positionIsBehindGroup, "Asking for a seek doesn't put the player in step")

        let stale = snapshot(position: 102, playing: true)
        let paused = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.pause, snapshot: stale, now: 162)).first)
        XCTAssertEqual(paused.position, 162, accuracy: 0.001, "The group's position, not the player's 102 s")
    }

    func testAPlayerBroughtIntoStepByAnAppliedGroupStateNoLongerCountsAsBehind() throws {
        var engine = engineWhosePlaySeekHasNotLanded()
        let skipped = state(counter: 2, origin: "A", position: 300, anchor: 161)
        _ = engine.handle(message(skipped), from: "A", snapshot: snapshot(position: 101, playing: true), now: 161)
        XCTAssertTrue(engine.positionIsBehindGroup)

        // Still landing a second later, inside the time a seek is given.
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 101, playing: true), now: 162)), [])
        XCTAssertTrue(engine.positionIsBehindGroup)
        // Then a tick sees the player where the group is.
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 302.1, playing: true), now: 163)), [])
        XCTAssertFalse(engine.positionIsBehindGroup)
        // So its own position counts again.
        let paused = try XCTUnwrap(
            broadcastStates(engine.handleLocalIntent(.pause, snapshot: snapshot(position: 304.2, playing: true), now: 165)).first
        )
        XCTAssertEqual(paused.position, 304.2, accuracy: 0.001, "Not the group's 304 s")
    }

    func testAHeldPlayerBroughtToAPausedGroupsPositionNoLongerCountsAsBehind() throws {
        // Held at 100 s while the group played on, then someone pauses the
        // group at 160 s: the pause's position is applied to the held player.
        var engine = engineInAGroupPlayingFrom100()
        let held = snapshot(position: 100, playing: false, held: true)
        _ = engine.tick(snapshot: held, now: 150)
        let pausedGroup = state(counter: 2, origin: "A", playing: false, position: 160, anchor: 160)
        XCTAssertEqual(commands(engine.handle(message(pausedGroup), from: "A", snapshot: held, now: 160)), [.seek(to: 160)])
        XCTAssertTrue(engine.positionIsBehindGroup, "Until the player is seen there")

        // A tick sees it there, still held.
        let moved = snapshot(position: 160, playing: false, held: true)
        XCTAssertEqual(commands(engine.tick(snapshot: moved, now: 162)), [])
        XCTAssertFalse(engine.positionIsBehindGroup)
        // So the viewer's Play is an ordinary one: no second seek.
        let play = engine.handleLocalIntent(.play, snapshot: snapshot(position: 160, playing: false), now: 170)
        XCTAssertEqual(commands(play), [])
        XCTAssertEqual(try XCTUnwrap(broadcastStates(play).first).position, 160, accuracy: 0.001)
    }

    func testAHeldPlayerThatNeverReachedAPausedGroupsPositionStaysBehind() throws {
        var engine = engineInAGroupPlayingFrom100()
        let held = snapshot(position: 100, playing: false, held: true)
        _ = engine.tick(snapshot: held, now: 150)
        let pausedGroup = state(counter: 2, origin: "A", playing: false, position: 160, anchor: 160)
        _ = engine.handle(message(pausedGroup), from: "A", snapshot: held, now: 160)

        // The seek didn't take effect: the player is still at 100 s.
        XCTAssertEqual(commands(engine.tick(snapshot: held, now: 162)), [])
        XCTAssertTrue(engine.positionIsBehindGroup)
        // The viewer's Play resumes the group from its own position and
        // moves the player there.
        let play = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 170)
        XCTAssertEqual(try XCTUnwrap(broadcastStates(play).first).position, 160, accuracy: 0.001)
        XCTAssertEqual(commands(play), [.seek(to: 160)])
    }

    func testAPlayerPausedWhereTheGroupPausedNoLongerCountsAsBehind() throws {
        // The Play's seek landed, and a Pause followed before a tick saw the
        // player in step. Paused at the group's position, it is in step.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false, held: true), now: 150)
        _ = engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 160)
        _ = engine.handleLocalIntent(.pause, snapshot: snapshot(position: 160.2, playing: true), now: 160.5)
        XCTAssertTrue(engine.positionIsBehindGroup)

        // Past the settle time, paused within reach of the group's 160.5 s.
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 160.3, playing: false), now: 163)), [])
        XCTAssertFalse(engine.positionIsBehindGroup)
        // So the next Play is an ordinary one, from the player's position.
        let play = engine.handleLocalIntent(.play, snapshot: snapshot(position: 160.3, playing: false), now: 170)
        XCTAssertEqual(commands(play), [], "No seek for a player already there")
        XCTAssertEqual(try XCTUnwrap(broadcastStates(play).first).position, 160.3, accuracy: 0.001)
    }

    func testAPlayerPausedElsewhereWhileTheGroupPlaysStaysBehind() {
        // Paused here only while the group plays on: the group passing the
        // player's position for a moment doesn't put it in step.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 150.2, playing: false, held: true), now: 150)
        XCTAssertTrue(engine.positionIsBehindGroup)
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 150.2, playing: false), now: 150.1)), [])
        XCTAssertTrue(engine.positionIsBehindGroup)
    }

    func testPlayOnAPlayingGroupWithNoHoldStillSendsAndAppliesNothing() {
        // As before: a player paused only here (by the sleep timer, say) is
        // left to drift correction once it plays.
        var engine = engineInAGroupPlayingFrom100()
        _ = engine.tick(snapshot: snapshot(position: 100, playing: false), now: 150)
        XCTAssertFalse(engine.positionIsBehindGroup)
        XCTAssertEqual(engine.handleLocalIntent(.play, snapshot: snapshot(position: 100, playing: false), now: 160), [])
    }

    // MARK: A hold seen the moment it begins

    func testAHoldSeenAsItBeginsCountsAsBehindBeforeAnyTick() {
        // A call declined straight away: the hold begins and the viewer
        // presses Play again before a tick has seen the held player. The
        // model can still read playing at that moment.
        var engine = engineInAGroupPlayingFrom100()
        engine.holdBegan(snapshot: snapshot(position: 150, playing: true, held: true))
        XCTAssertTrue(engine.positionIsBehindGroup)
        XCTAssertFalse(engine.hasPendingApply)

        let effects = engine.handleLocalIntent(.play, snapshot: snapshot(position: 150, playing: false), now: 150.5)
        XCTAssertEqual(broadcastStates(effects), [], "The group already plays")
        XCTAssertEqual(commands(effects), [.seek(to: 150.5)], "The player joins the group where it is now")
    }

    func testAHoldThatBeginsOnAPausedGroupOrAnotherTitleIsNotBehind() {
        var paused = joinedEngine(
            group: state(counter: 1, origin: "A", playing: false, position: 100, anchor: 100), now: 100)
        paused.holdBegan(snapshot: snapshot(position: 100, playing: false, held: true))
        XCTAssertFalse(paused.positionIsBehindGroup, "A paused group isn't moving on")

        var elsewhere = engineInAGroupPlayingFrom100()
        elsewhere.holdBegan(snapshot: snapshot(title: otherMovie, position: 10, playing: false, held: true))
        XCTAssertFalse(elsewhere.positionIsBehindGroup, "Something that isn't the group's title")

        var nothing = engineInAGroupPlayingFrom100()
        nothing.holdBegan(snapshot: snapshot(title: nil, position: 0, playing: false, ready: false, held: true))
        XCTAssertFalse(nothing.positionIsBehindGroup)

        var alone = PrismSyncEngine(localID: "A", mayStartGroup: true)
        alone.holdBegan(snapshot: snapshot(position: 10, playing: false, held: true))
        XCTAssertFalse(alone.positionIsBehindGroup, "No group yet")
        XCTAssertNil(alone.groupState, "And none is offered because of the hold")
    }

    func testASampleOfAPlayerThatIsNotHeldChangesNothing() {
        var engine = engineInAGroupPlayingFrom100()
        let before = engine.groupState
        engine.holdBegan(snapshot: snapshot(position: 150, playing: true))
        XCTAssertFalse(engine.positionIsBehindGroup)
        XCTAssertEqual(engine.groupState, before)
        // Drift correction carries on as before.
        XCTAssertFalse(commands(engine.tick(snapshot: snapshot(position: 166, playing: true), now: 160)).isEmpty)
    }

    func testASampledHoldDropsAPendingGroupPlayAtOnce() {
        var engine = engineInAGroupPlayingFrom100()
        engine.markPendingApply()
        engine.holdBegan(snapshot: snapshot(position: 150, playing: false, held: true))
        // Dropped at the sample, as the next tick would, so a hold that ends
        // before that tick can't leave it to play. Nothing is applied.
        XCTAssertFalse(engine.hasPendingApply, "The sample drops the group's Play")
        XCTAssertEqual(commands(engine.tick(snapshot: snapshot(position: 150, playing: false, held: true), now: 151)), [])
        XCTAssertFalse(engine.hasPendingApply)
        XCTAssertTrue(engine.positionIsBehindGroup)
    }

    func testAHeldPlayerStoppedOnAnErrorIsNotRenewedByTheGroupsPlayFromDuringTheHold() {
        // A renewal is a fresh load, which would start playing. While the
        // player is held the group's play asks for none.
        var engine = engineInAGroupPlayingFrom100()
        var stopped = snapshot(position: 150, playing: false, ready: false, held: true)
        stopped.needsRenewal = true
        for now in [160.0, 161, 170] {
            XCTAssertEqual(commands(engine.tick(snapshot: stopped, now: now)), [], "\(now)")
        }
        // The call ends with nothing else holding the player. The same
        // group state still renews nothing: it would start playing after
        // the call by itself.
        stopped.isLocallyHeld = false
        for now in [171.0, 172, 180] {
            XCTAssertEqual(commands(engine.tick(snapshot: stopped, now: now)), [], "\(now)")
        }
        // A new state from the group renews the player at its position.
        let effects = engine.handle(
            message(state(counter: 2, origin: "A", position: 200, anchor: 181)),
            from: "A", snapshot: stopped, now: 181
        )
        XCTAssertEqual(commands(effects), [.renew(at: 200)])
    }

    func testTheViewersPlayAfterTheHoldLetsTheGroupRenewAStoppedPlayer() {
        var engine = engineInAGroupPlayingFrom100()
        var stopped = snapshot(position: 150, playing: false, ready: false, held: true)
        stopped.needsRenewal = true
        XCTAssertEqual(commands(engine.tick(snapshot: stopped, now: 160)), [])
        stopped.isLocallyHeld = false
        XCTAssertEqual(commands(engine.tick(snapshot: stopped, now: 161)), [])
        // The viewer's own Play there: the group already plays, so nothing
        // is sent, and the next tick renews as with no hold.
        _ = engine.handleLocalIntent(.play, snapshot: stopped, now: 162)
        XCTAssertEqual(commands(engine.tick(snapshot: stopped, now: 163)), [.renew(at: 163)])
    }

    func testASpeedChangeOrPauseWhenNotHeldKeepsThePlayersPosition() throws {
        // As before the hold existed: a player that isn't held sends its own position.
        var engine = engineInAGroupPlayingFrom100()
        let own = snapshot(position: 100, playing: false, rate: 1.5)
        let sped = try XCTUnwrap(broadcastStates(engine.handleLocalIntent(.rate(1.5), snapshot: own, now: 160)).first)
        XCTAssertEqual(sped.position, 100)
        XCTAssertEqual(sped.rate, 1.5)
        XCTAssertTrue(sped.isPlaying)

        var other = engineInAGroupPlayingFrom100()
        let paused = try XCTUnwrap(
            broadcastStates(other.handleLocalIntent(.pause, snapshot: snapshot(position: 100, playing: false), now: 160)).first
        )
        XCTAssertEqual(paused.position, 100)
        XCTAssertFalse(paused.isPlaying)
    }

    func testAViewerPausedOnlyHereIsNotCorrected() {
        // The sleep timer paused this device; the group plays on.
        var engine = playingEngine()

        for now in [200.0, 260, 900] {
            let effects = engine.tick(snapshot: snapshot(position: 100, playing: false), now: now)
            XCTAssertEqual(effects, [], "A local pause was undone at \(now)")
        }
        XCTAssertFalse(engine.isNudging)
        XCTAssertEqual(engine.groupState?.isPlaying, true, "The group's state is untouched")
    }

    func testAPausedGroupIsNotDriftCorrected() {
        var engine = seededEngine(position: 30, playing: false, now: 100)

        let effects = engine.tick(snapshot: snapshot(position: 80, playing: false), now: 200)

        XCTAssertEqual(effects, [])
    }

    func testDriftIsNotCorrectedOnAnotherTitle() {
        var engine = playingEngine()

        let other = engine.tick(snapshot: snapshot(title: otherMovie, position: 5), now: 200)
        let none = engine.tick(snapshot: snapshot(title: nil, position: 5), now: 201)
        let notReady = engine.tick(snapshot: snapshot(position: 5, ready: false), now: 202)

        XCTAssertEqual(other, [])
        XCTAssertEqual(none, [])
        XCTAssertEqual(notReady, [])
    }

    func testALocalActionDuringANudgeRestoresTheSpeedFirst() {
        var engine = playingEngine()
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)
        XCTAssertTrue(engine.isNudging)

        let effects = engine.handleLocalIntent(
            .pause, snapshot: snapshot(position: 101.9, playing: false, rate: 0.95), now: 201
        )

        XCTAssertEqual(effects, [
            .apply(.setRate(1)),
            .broadcast(message(state(counter: 2, origin: "A", playing: false, position: 101.9, anchor: 201))),
        ])
        XCTAssertFalse(engine.isNudging)
    }

    func testAGroupStateDuringANudgeRestoresTheGroupSpeed() {
        var engine = playingEngine()
        _ = engine.peersJoined(["B"], now: 100)
        _ = engine.tick(snapshot: snapshot(position: 101), now: 200)
        XCTAssertTrue(engine.isNudging)

        // "B" pauses the group at 101.5.
        let paused = state(counter: 2, origin: "B", playing: false, position: 101.5, anchor: 201)
        let effects = engine.handle(message(paused), from: "B", snapshot: snapshot(position: 101.7, rate: 0.95), now: 201)

        XCTAssertEqual(effects, [.apply(.setRate(1)), .apply(.pause)])
        XCTAssertFalse(engine.isNudging)
    }

    // MARK: Peers

    func testNewPeersGetTheStateAndAClockProbe() throws {
        var engine = seededEngine(position: 30, now: 101)
        let group = try XCTUnwrap(engine.groupState)

        // Our own ID in the list is skipped.
        let effects = engine.peersJoined(["B", "A", "C"], now: 150)

        XCTAssertEqual(effects, [
            .send(message(group), to: "B"), ping(150, to: "B"),
            .send(message(group), to: "C"), ping(150, to: "C"),
        ])
        XCTAssertEqual(engine.peerCount, 2)
    }

    func testPeersAlreadyKnownGetNothingAgain() throws {
        var engine = seededEngine(position: 30, now: 101)
        let group = try XCTUnwrap(engine.groupState)
        _ = engine.peersJoined(["B", "C"], now: 150)

        let effects = engine.peersJoined(["B", "D", "C"], now: 160)

        XCTAssertEqual(effects, [.send(message(group), to: "D"), ping(160, to: "D")])
        XCTAssertEqual(engine.peerCount, 3)

        let again = engine.peersJoined(["B", "C", "D", "A"], now: 161)
        XCTAssertEqual(again, [])
        XCTAssertEqual(engine.peerCount, 3)
    }

    func testAJoinerStillWaitingForTheGroupAsksEachNewPeerForIt() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)

        // The first hello may have reached nobody, so the peer that just
        // appeared is asked directly.
        let effects = engine.peersJoined(["A"], now: 100)

        XCTAssertEqual(effects, [.send(PrismWireMessage(.hello), to: "A"), ping(100, to: "A")])
        XCTAssertEqual(engine.peerCount, 1)
    }

    func testTheInitiatorOnlyProbesANewPeerWhileItHasNoState() {
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: true)
        _ = engine.start(now: 100)

        let effects = engine.peersJoined(["B"], now: 100)

        XCTAssertEqual(effects, [ping(100, to: "B")])
        XCTAssertEqual(engine.peerCount, 1)
    }

    func testAJoinerThatHasTheStateSendsItToNewPeersRatherThanAsking() {
        let group = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var engine = joinedEngine(group: group, now: 1_000)

        let effects = engine.peersJoined(["C"], now: 1_005)

        XCTAssertEqual(effects, [.send(message(group), to: "C"), ping(1_005, to: "C")])
    }

    // MARK: The participant list

    func testUpdatePeersGreetsNewParticipantsInOrderAndSkipsThisDevice() throws {
        var engine = seededEngine(position: 30, now: 101)
        let group = try XCTUnwrap(engine.groupState)

        let effects = engine.updatePeers(["C", "A", "B"], now: 150)

        XCTAssertEqual(effects, [
            .send(message(group), to: "B"), ping(150, to: "B"),
            .send(message(group), to: "C"), ping(150, to: "C"),
        ])
        XCTAssertEqual(engine.peerCount, 2)

        let again = engine.updatePeers(["A", "B", "C"], now: 151)
        XCTAssertEqual(again, [])
        XCTAssertEqual(engine.peerCount, 2)
    }

    func testUpdatePeersForgetsParticipantsWhoLeft() throws {
        var engine = seededEngine(position: 30, now: 100)
        let group = try XCTUnwrap(engine.groupState)
        _ = engine.updatePeers(["A", "B", "C"], now: 100)
        let pong = PrismWireMessage(.pong(pingSentAt: 100, receivedAt: 110.25, repliedAt: 110.5))
        _ = engine.handle(pong, from: "B", snapshot: snapshot(position: 30), now: 100.75)
        XCTAssertTrue(engine.clock.hasEstimate(for: "B"))

        let left = engine.updatePeers(["A", "C"], now: 120)
        XCTAssertEqual(left, [], "Nothing is sent when someone leaves")
        XCTAssertEqual(engine.peerCount, 1)
        XCTAssertFalse(engine.clock.hasEstimate(for: "B"))
        XCTAssertEqual(engine.groupState, group)

        // Back again: a new peer once more.
        let back = engine.updatePeers(["A", "B", "C"], now: 130)
        XCTAssertEqual(back, [.send(message(group), to: "B"), ping(130, to: "B")])
        XCTAssertEqual(engine.peerCount, 2)

        let alone = engine.updatePeers([], now: 140)
        XCTAssertEqual(alone, [])
        XCTAssertEqual(engine.peerCount, 0)
        XCTAssertEqual(engine.groupState, group)
    }

    func testOneParticipantLeavingAsAnotherJoins() throws {
        var engine = seededEngine(position: 30, now: 100)
        let group = try XCTUnwrap(engine.groupState)
        _ = engine.updatePeers(["A", "B"], now: 100)

        let effects = engine.updatePeers(["A", "C"], now: 110)

        XCTAssertEqual(effects, [.send(message(group), to: "C"), ping(110, to: "C")])
        XCTAssertEqual(engine.peerCount, 1)
    }

    func testAPeerOnlyKnownFromAMessageIsDroppedOnceTheListLeavesItOut() {
        var engine = seededEngine()
        _ = engine.updatePeers(["A", "B"], now: 100)
        // A message from someone SharePlay doesn't list.
        _ = engine.handle(PrismWireMessage(.ping(sentAt: 5)), from: "Z", snapshot: snapshot(), now: 101)
        XCTAssertEqual(engine.peerCount, 2)

        _ = engine.updatePeers(["A", "B"], now: 102)

        XCTAssertEqual(engine.peerCount, 1)
    }

    func testAPingIsAnsweredWithAPong() {
        var engine = seededEngine()
        _ = engine.peersJoined(["B"], now: 100)

        let effects = engine.handle(PrismWireMessage(.ping(sentAt: 42)), from: "B", snapshot: snapshot(), now: 300)

        XCTAssertEqual(
            effects,
            [.send(PrismWireMessage(.pong(pingSentAt: 42, receivedAt: 300, repliedAt: 300)), to: "B")]
        )
    }

    func testAPongIsRecordedAndAnswersNothing() {
        var engine = seededEngine()
        _ = engine.peersJoined(["B"], now: 100)

        // Sent at 100, held by "B" from 70.25 to 70.5, back at 100.75.
        let pong = PrismWireMessage(.pong(pingSentAt: 100, receivedAt: 70.25, repliedAt: 70.5))
        let effects = engine.handle(pong, from: "B", snapshot: snapshot(), now: 100.75)

        XCTAssertEqual(effects, [])
        XCTAssertEqual(engine.clock.offset(for: "B"), -30)
        XCTAssertEqual(engine.clock.roundTrip(for: "B"), 0.5)
    }

    func testHelloIsAnsweredWithTheState() throws {
        var engine = seededEngine(position: 30, now: 101)
        let group = try XCTUnwrap(engine.groupState)
        _ = engine.peersJoined(["B"], now: 101)

        let effects = engine.handle(PrismWireMessage(.hello), from: "B", snapshot: snapshot(position: 40), now: 111)

        XCTAssertEqual(effects, [.send(message(group), to: "B")])
    }

    func testHelloFromAPeerNotSeenBeforeGetsTheStateOnce() throws {
        var engine = seededEngine(position: 30, now: 101)
        let group = try XCTUnwrap(engine.groupState)

        let effects = engine.handle(PrismWireMessage(.hello), from: "C", snapshot: snapshot(position: 40), now: 111)

        XCTAssertEqual(effects, [.send(message(group), to: "C"), ping(111, to: "C")])
        XCTAssertEqual(engine.peerCount, 1)
    }

    func testHelloGetsNoAnswerWhileThereIsNoState() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        _ = engine.peersJoined(["C"], now: 100)

        let effects = engine.handle(PrismWireMessage(.hello), from: "C", snapshot: snapshot(position: 40), now: 101)

        XCTAssertEqual(effects, [])
        XCTAssertNil(engine.groupState, "A hello doesn't make a joiner seed")
    }

    func testAStatePassedToALaterJoinerIsOnThisDeviceClock() throws {
        // "B" learns that "A"'s clock runs 10 s ahead, takes its state, and
        // then hands that state to "C" anchored on B's own clock.
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let pong = PrismWireMessage(.pong(pingSentAt: 100, receivedAt: 110.25, repliedAt: 110.5))
        _ = engine.handle(pong, from: "A", snapshot: .idle, now: 100.75)
        let incoming = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        _ = engine.handle(message(incoming), from: "A", snapshot: snapshot(position: 52), now: 992)

        let effects = engine.handle(PrismWireMessage(.hello), from: "C", snapshot: snapshot(position: 53), now: 993)

        let passedOn = state(counter: 1, origin: "A", position: 50, anchor: 990)
        XCTAssertEqual(effects, [.send(message(passedOn), to: "C"), ping(993, to: "C")])
    }

    func testMessagesOfAnotherProtocolVersionAreIgnored() {
        var engine = PrismSyncEngine(localID: "B", mayStartGroup: false)
        _ = engine.start(now: 100)
        let group = state(counter: 1, origin: "A", position: 600, anchor: 100)

        let future: [PrismWireMessage] = [
            PrismWireMessage(.state(group), version: PrismWireMessage.currentVersion + 1),
            PrismWireMessage(.hello, version: PrismWireMessage.currentVersion + 1),
            PrismWireMessage(.ping(sentAt: 100), version: PrismWireMessage.currentVersion + 1),
            PrismWireMessage(.pong(pingSentAt: 99, receivedAt: 150, repliedAt: 150), version: 0),
        ]
        for message in future {
            let effects = engine.handle(message, from: "A", snapshot: snapshot(position: 0, playing: false), now: 100)
            XCTAssertEqual(effects, [], "Version \(message.version) should be ignored")
        }
        XCTAssertNil(engine.groupState)
        XCTAssertEqual(engine.peerCount, 0, "An ignored message doesn't introduce its sender")
        XCTAssertFalse(engine.clock.hasEstimate(for: "A"))
    }

    func testMessagesFromOurOwnIDAreIgnored() throws {
        var engine = seededEngine(id: "A", position: 30, now: 101)
        let before = try XCTUnwrap(engine.groupState)

        let newer = state(counter: 9, origin: "A", playing: false, position: 900, anchor: 110)
        let messages: [PrismWireMessage] = [
            message(newer),
            PrismWireMessage(.hello),
            PrismWireMessage(.ping(sentAt: 110)),
            PrismWireMessage(.pong(pingSentAt: 100, receivedAt: 150, repliedAt: 150)),
        ]
        for own in messages {
            let effects = engine.handle(own, from: "A", snapshot: snapshot(position: 39), now: 110)
            XCTAssertEqual(effects, [])
        }
        XCTAssertEqual(engine.groupState, before)
        XCTAssertEqual(engine.peerCount, 0)
        XCTAssertFalse(engine.clock.hasEstimate(for: "A"))
    }

    func testAPeerThatLeftIsForgotten() throws {
        var engine = seededEngine(position: 30, now: 100)
        let group = try XCTUnwrap(engine.groupState)
        _ = engine.peersJoined(["B", "C"], now: 100)
        let pong = PrismWireMessage(.pong(pingSentAt: 100, receivedAt: 110.25, repliedAt: 110.5))
        _ = engine.handle(pong, from: "B", snapshot: snapshot(position: 30), now: 100.75)
        XCTAssertEqual(engine.clock.offset(for: "B"), 10)
        XCTAssertEqual(engine.peerCount, 2)

        engine.peerLeft("B")

        XCTAssertEqual(engine.peerCount, 1)
        XCTAssertFalse(engine.clock.hasEstimate(for: "B"))
        XCTAssertEqual(engine.clock.offset(for: "B"), 0)
        XCTAssertEqual(engine.groupState, group, "Leaving takes nothing with it")

        // It is no longer probed.
        let tick = engine.tick(snapshot: snapshot(position: 80), now: 150)
        XCTAssertEqual(pingedPeers(tick), ["C"])

        // Coming back, it is a new peer again: state, probe, quick probes.
        let rejoined = engine.peersJoined(["B"], now: 160)
        XCTAssertEqual(rejoined, [.send(message(group), to: "B"), ping(160, to: "B")])
        XCTAssertEqual(engine.peerCount, 2)
        let quick = engine.tick(snapshot: snapshot(position: 91), now: 161)
        XCTAssertTrue(pingedPeers(quick).contains("B"), "A peer that came back is probed quickly again")
    }

    func testAnUnknownPeerLeavingChangesNothing() {
        var engine = seededEngine()
        _ = engine.peersJoined(["B"], now: 100)

        engine.peerLeft("nobody")

        XCTAssertEqual(engine.peerCount, 1)
    }

    // MARK: Clock probes

    func testThreeQuickProbesThenOneEveryTenSeconds() {
        // No start and nothing loaded, so ticks hold probes and nothing else.
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: false)
        let first = engine.peersJoined(["B"], now: 100)
        XCTAssertEqual(first, [ping(100, to: "B")])

        var sentAt: [Double] = [100]
        var now = 100.0
        while now < 135 {
            now += 0.5
            let effects = engine.tick(snapshot: .idle, now: now)
            if effects.isEmpty { continue }
            XCTAssertEqual(effects, [ping(now, to: "B")])
            sentAt.append(now)
        }

        XCTAssertEqual(sentAt, [100, 101, 102, 112, 122, 132])
    }

    func testEachPeerIsProbedOnItsOwnSchedule() {
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: false)
        _ = engine.peersJoined(["C"], now: 100)
        _ = engine.peersJoined(["B"], now: 100.5)

        // "C" is due at 101, "B" not until 101.5.
        let first = engine.tick(snapshot: .idle, now: 101)
        XCTAssertEqual(first, [ping(101, to: "C")])

        let second = engine.tick(snapshot: .idle, now: 101.5)
        XCTAssertEqual(second, [ping(101.5, to: "B")])

        // Both due: in a fixed order.
        let both = engine.tick(snapshot: .idle, now: 103)
        XCTAssertEqual(both, [ping(103, to: "B"), ping(103, to: "C")])
    }

    func testTheProbeScheduleIsConfigurable() {
        var configuration = PrismSyncEngine.Configuration()
        configuration.initialPingCount = 1
        configuration.pingInterval = 4
        var engine = PrismSyncEngine(localID: "A", mayStartGroup: false, configuration: configuration)
        _ = engine.peersJoined(["B"], now: 100)

        var sentAt: [Double] = []
        for now in stride(from: 101.0, through: 110, by: 1) {
            if !engine.tick(snapshot: .idle, now: now).isEmpty { sentAt.append(now) }
        }

        XCTAssertEqual(sentAt, [104, 108])
    }

    func testProbesGoOutAlongsideOtherWork() {
        // A tick that corrects drift still probes.
        var engine = playingEngine()
        _ = engine.peersJoined(["B"], now: 100)

        let effects = engine.tick(snapshot: snapshot(position: 110), now: 200)

        XCTAssertEqual(effects, [ping(200, to: "B"), .apply(.seek(to: 100))])
    }

    // MARK: Configuration

    func testDefaultConfiguration() {
        let configuration = PrismSyncEngine.Configuration()
        XCTAssertEqual(configuration.ignoredDrift, 0.4)
        XCTAssertEqual(configuration.nudgeSettledDrift, 0.15)
        XCTAssertEqual(configuration.seekThreshold, 2.5)
        XCTAssertEqual(configuration.nudgeFactor, 0.05)
        XCTAssertEqual(configuration.settleInterval, 1.5)
        XCTAssertEqual(configuration.seedTimeout, 4)
        XCTAssertEqual(configuration.pingInterval, 10)
        XCTAssertEqual(configuration.initialPingInterval, 1)
        XCTAssertEqual(configuration.initialPingCount, 3)
        XCTAssertEqual(configuration.seekNoChangeTolerance, 0.4)
    }

    // MARK: Review follow-ups

    /// A peer that missed the group's newer state (its reply was lost as it
    /// joined) and offers an older one gets the current state back, instead
    /// of being ignored and left playing on its own.
    func testAnOlderStateFromAPeerIsAnsweredWithTheCurrentOne() {
        var engine = seededEngine(position: 0, now: 100)
        _ = engine.handleLocalIntent(.seek(to: 600), snapshot: snapshot(position: 10), now: 110)
        let current = try! XCTUnwrap(engine.groupState)
        // B seeds its own position after not hearing from anyone.
        let stale = state(counter: 1, origin: "B", position: 0, anchor: 112)
        let effects = engine.handle(message(stale), from: "B", snapshot: snapshot(position: 602), now: 112)
        XCTAssertTrue(effects.contains(.send(PrismWireMessage(.state(current)), to: "B")))
        XCTAssertEqual(engine.groupState, current, "The older state is never adopted")
    }

    /// The same state coming back, or a duplicate, gets no reply, so two
    /// peers can never answer each other forever.
    func testTheSameStateComingBackGetsNoReply() {
        var engine = seededEngine(position: 0, now: 100)
        // B is already known, so it isn't greeted with the state as new.
        _ = engine.peersJoined(["B"], now: 100.5)
        let current = try! XCTUnwrap(engine.groupState)
        let effects = engine.handle(message(current), from: "B", snapshot: snapshot(position: 1), now: 101)
        XCTAssertFalse(effects.contains { effect in
            if case .send(let message, _) = effect, case .state = message.body { return true }
            return false
        })
    }

    /// Playing here while the group is paused only comes from a path that
    /// isn't the viewer's, such as a retry: the player is paused again at
    /// the group's position.
    func testPlayingWhileTheGroupIsPausedIsPausedAgain() {
        var engine = seededEngine(position: 300, playing: false, now: 100)
        let effects = engine.tick(snapshot: snapshot(position: 305, playing: true), now: 110)
        XCTAssertEqual(commands(effects), [.pause, .seek(to: 300)])
        // Settling: nothing more straight away.
        XCTAssertTrue(commands(engine.tick(snapshot: snapshot(position: 300, playing: true), now: 110.5)).isEmpty)
    }

    /// Paused here while the group plays (the viewer's own pause, say) is
    /// still left alone.
    func testPausedHereWhileTheGroupPlaysIsLeftAlone() {
        var engine = seededEngine(position: 300, playing: true, now: 100)
        let effects = engine.tick(snapshot: snapshot(position: 300, playing: false), now: 110)
        XCTAssertTrue(commands(effects).isEmpty)
    }

    /// B passed A's state on to C before B knew A's clock; A then leaves
    /// before C hears from it. B's corrected anchor reaches C, so C ends up
    /// in step with A's real position without anyone pressing anything.
    func testARelayedStateIsCorrectedWhenTheWriterHasLeft() throws {
        // A's clock runs 10 s ahead of B's and C's.
        let fromA = state(counter: 1, origin: "A", position: 50, anchor: 1_010)
        var b = joinedEngine(id: "B", group: fromA, now: 1_000)
        XCTAssertEqual(b.groupState?.anchorTime, 1_010, "No clock estimate yet")

        // C joins and takes B's copy, anchored on B's (uncorrected) reading.
        var c = PrismSyncEngine(localID: "C", mayStartGroup: false)
        _ = c.start(now: 1_001)
        let relayed = try XCTUnwrap(b.groupState)
        _ = c.handle(message(relayed), from: "B", snapshot: snapshot(position: 0, playing: false), now: 1_001)
        XCTAssertEqual(c.groupState?.anchorTime, 1_010)

        // B learns A's offset and passes the correction on.
        let pong = PrismWireMessage(.pong(pingSentAt: 1_001, receivedAt: 1_011.25, repliedAt: 1_011.5))
        let correction = b.handle(pong, from: "A", snapshot: snapshot(position: 51), now: 1_001.75)
        let corrected = try XCTUnwrap(broadcastStates(correction).first)
        XCTAssertEqual(corrected.anchorTime, 1_000)
        XCTAssertEqual(corrected.revision, fromA.revision)

        // A has left; C takes B's correction for the same revision.
        c.peerLeft("A")
        _ = c.handle(message(corrected), from: "B", snapshot: snapshot(position: 51), now: 1_002)
        XCTAssertEqual(c.groupState?.anchorTime, 1_000)
        XCTAssertEqual(c.groupState?.revision, fromA.revision)
        XCTAssertEqual(c.expectedPosition(at: 1_002), 52)
    }

    /// A same-revision copy from someone C didn't take its state from
    /// changes nothing, so two relays can't keep overwriting each other.
    func testASameRevisionCopyFromAnotherRelayIsIgnored() throws {
        let fromA = state(counter: 1, origin: "A", position: 50, anchor: 1_000)
        var c = joinedEngine(id: "C", group: fromA, now: 1_000)
        _ = c.peersJoined(["D"], now: 1_000)
        var other = fromA
        other.anchorTime = 1_005
        let effects = c.handle(message(other), from: "D", snapshot: snapshot(position: 50), now: 1_000.5)
        XCTAssertTrue(effects.isEmpty)
        XCTAssertEqual(c.groupState?.anchorTime, 1_000)
    }

    // MARK: Renewing a player stopped on an error

    private func stopped(position: Double = 300) -> PrismPlayerSnapshot {
        var player = snapshot(position: position, playing: false, ready: false)
        player.needsRenewal = true
        return player
    }

    /// A Silo session that ended during a long pause leaves the player on
    /// Retry. When the group plays, it gets a fresh session at the group's
    /// position instead of sitting there.
    func testAStoppedPlayerIsRenewedAtTheGroupPositionWhenTheGroupPlays() {
        let paused = state(counter: 1, origin: "A", playing: false, position: 300, anchor: 100)
        var engine = joinedEngine(group: paused, now: 100)

        // Paused group: the player stays on Retry and nothing is asked.
        XCTAssertTrue(commands(engine.tick(snapshot: stopped(), now: 1_000)).isEmpty)

        // The group plays.
        let resumed = state(counter: 2, origin: "A", position: 300, anchor: 1_200)
        let effects = engine.handle(message(resumed), from: "A", snapshot: stopped(), now: 1_200)
        XCTAssertEqual(commands(effects), [.renew(at: 300)])
        XCTAssertTrue(engine.hasPendingApply, "The group's state applies once the new session is ready")

        // Ready again: the usual apply follows.
        let ready = engine.tick(snapshot: snapshot(position: 300, playing: false), now: 1_204)
        XCTAssertEqual(commands(ready), [.seek(to: 304), .play])
    }

    /// Renewals that keep failing back off and stop after three, leaving
    /// the viewer's own Retry.
    func testRenewalsBackOffAndStopAfterThreeTries() {
        let playing = state(counter: 1, origin: "A", position: 0, anchor: 100)
        var engine = joinedEngine(group: playing, now: 100)
        var renewedAt: [Double] = []
        for second in stride(from: 101.0, through: 200, by: 1) {
            if commands(engine.tick(snapshot: stopped(), now: second)).contains(where: {
                if case .renew = $0 { return true } else { return false }
            }) {
                renewedAt.append(second)
            }
        }
        XCTAssertEqual(renewedAt, [101, 106, 116])
    }

    /// Once a renewal works, a later error gets its full set of tries.
    func testRenewalTriesResetOncePlaybackIsBack() {
        let playing = state(counter: 1, origin: "A", position: 0, anchor: 100)
        var engine = joinedEngine(group: playing, now: 100)
        XCTAssertFalse(commands(engine.tick(snapshot: stopped(), now: 101)).isEmpty)
        // Back and ready.
        _ = engine.tick(snapshot: snapshot(position: 2, playing: true), now: 102)
        // Fails again a while later: renewed straight away.
        let again = engine.tick(snapshot: stopped(), now: 103)
        XCTAssertEqual(commands(again), [.renew(at: 3)])
    }
}
