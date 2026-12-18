import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

final class DeviceHandoffTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1000)

    private func item(_ position: Double = 30, source: String = "edition") -> DeviceHandoffSnapshot {
        .init(contentId: "movie", fileId: 42, sourceID: source, position: position,
              speed: 1.5, audioTrackIndex: 1, subtitleTrackIndex: -1)
    }

    private func offer() -> DeviceHandoffRecord {
        .init(id: UUID(), expires: now.addingTimeInterval(60), snapshot: item())
    }

    func testTransferRefreshesPositionOnlyAfterClaim() throws {
        var record = offer()
        for phase in [DeviceHandoffRecord.Phase.claimed, .ready, .playing, .committed] {
            var next = record
            next.phase = phase
            if phase == .claimed { next.receiver = UUID() }
            if phase == .ready { next.snapshot = item(55) }
            XCTAssertTrue(record.accepts(next, at: now))
            XCTAssertFalse(next.accepts(record, at: now))
            XCTAssertFalse(next.accepts(next, at: now))
            record = try JSONDecoder().decode(DeviceHandoffRecord.self, from: JSONEncoder().encode(next))
            XCTAssertEqual(record, next)
        }
    }

    func testRejectsLateWrongOrChangedAcknowledgements() {
        var ready = offer()
        ready.phase = .ready
        ready.receiver = UUID()
        var ack = ready
        ack.phase = .playing
        XCTAssertFalse(ready.accepts(ack, at: ready.expires))
        XCTAssertFalse(ready.accepts(ack, at: now.addingTimeInterval(-120)))
        XCTAssertFalse(offer().accepts(ack, at: now))
        ack.receiver = UUID()
        XCTAssertFalse(ready.accepts(ack, at: now))
        ack.receiver = ready.receiver
        ack.snapshot = item(source: "other")
        XCTAssertFalse(ready.accepts(ack, at: now))
        ack.snapshot = item(600)
        XCTAssertFalse(ready.accepts(ack, at: now))
        ack.snapshot = ready.snapshot
        ready.phase = .cancelled
        XCTAssertFalse(ready.accepts(ack, at: now))
    }

    func testOnlyReceiverCanCollectExistingCommitAfterExpiry() {
        var ready = offer()
        ready.receiver = UUID()
        ready.phase = .ready
        var playing = ready
        playing.phase = .playing
        var commit = playing
        commit.phase = .committed
        let late = ready.expires.addingTimeInterval(1)
        XCTAssertFalse(ready.accepts(playing, at: late))
        XCTAssertFalse(playing.live(at: late))
        XCTAssertTrue(playing.accepts(commit, at: late, publishedAt: now))
        XCTAssertFalse(playing.accepts(commit, at: late, publishedAt: ready.expires))
        XCTAssertFalse(playing.accepts(commit, at: late))
        XCTAssertFalse(playing.accepts(commit, at: late.addingTimeInterval(10), publishedAt: now))
    }

    func testEditionNeverFallsBackOrAcceptsAmbiguousSourceHashes() {
        XCTAssertTrue(item().permitsEdition(content: "movie", selected: 42, available: [41, 42], duration: 60))
        XCTAssertFalse(item().permitsEdition(content: "episode", selected: 42, available: [42], duration: 60))
        XCTAssertFalse(item().permitsEdition(content: "movie", selected: 41, available: [41], duration: 60))
        XCTAssertFalse(item().permitsEdition(content: "movie", selected: 42, available: [42, 42], duration: 60))
        XCTAssertFalse(item().permitsEdition(content: "movie", selected: 42, available: [42], duration: 30))
        XCTAssertTrue(item().permitsNativeSources(["edition"]) { _ in 42 })
        XCTAssertFalse(item().permitsNativeSources(["other"]) { _ in 42 })
        XCTAssertFalse(item().permitsNativeSources(["edition", "collision"]) { _ in 42 })
        XCTAssertFalse(item().permitsNativeSources([]) { _ in 42 })
    }

    func testFailedStartCannotSkipConfirmation() {
        var request = offer()
        var claim = request
        claim.phase = .claimed
        claim.receiver = UUID()
        var fake = claim
        fake.phase = .committed
        XCTAssertFalse(claim.accepts(fake, at: now))
        fake.phase = .playing
        XCTAssertFalse(request.accepts(fake, at: now))
        for invalid in [Double.nan, .infinity, -1] {
            request.snapshot = item(invalid)
            XCTAssertFalse(request.live(at: now))
        }
    }
}

extension DeviceHandoffTests {
    @MainActor private final class Storage: DeviceHandoffStorage {
        var value: DeviceHandoffRecord { didSet { revision += 1 } }
        var revision = 0
        var delayed: (record: DeviceHandoffRecord, revision: Int)?
        func deliverDelayedCommit() -> Bool {
            guard let delayed, delayed.revision == revision else { return false }
            value = delayed.record
            return true
        }
        var persistBeforeError = false
        var clearAfterCommit = false
        var failReads = 0
        var loseCancellationReply = false
        init(_ value: DeviceHandoffRecord) { self.value = value }
        func read() async throws -> DeviceHandoffRecord? {
            if failReads > 0 {
                failReads -= 1
                throw URLError(.timedOut)
            }
            return value
        }
        func save(_ record: DeviceHandoffRecord) async throws {
            if record.phase == .committed {
                if persistBeforeError {
                    value = record
                    if clearAfterCommit { value.snapshot = nil }
                } else {
                    delayed = (record, revision)
                }
                throw URLError(.networkConnectionLost)
            }
            value = record
            if loseCancellationReply { throw URLError(.networkConnectionLost) }
        }
    }

    @MainActor func testLostCommitReplySurvivesReceiverCleanup() async {
        var playing = offer()
        playing.phase = .playing
        playing.receiver = UUID()
        let store = Storage(playing)
        store.persistBeforeError = true
        store.clearAfterCommit = true
        store.failReads = 6
        var outcome = await playing.publishCommit(to: store)
        for _ in 0..<6 {
            XCTAssertEqual(outcome, .unresolved)
            outcome = await playing.reconcileCommit(in: store)
        }
        XCTAssertEqual(outcome, .committed)
        XCTAssertEqual(store.value.phase, .committed)
        XCTAssertNil(store.value.cleaned(by: playing, consumed: false))
    }

    @MainActor func testFailedCommitFencesPendingWrite() async {
        var playing = offer()
        playing.phase = .playing
        playing.receiver = UUID()
        let store = Storage(playing)
        let committed = await playing.publishCommit(to: store)
        XCTAssertEqual(committed, .cancelled)
        XCTAssertEqual(store.delayed?.record.phase, .committed)
        XCTAssertFalse(store.deliverDelayedCommit())
        XCTAssertEqual(store.value.phase, .cancelled)
        XCTAssertNil(store.value.snapshot)
    }

    @MainActor func testLostCancellationReplyRequiresConfirmationBeforeResuming() async {
        var playing = offer()
        playing.phase = .playing
        playing.receiver = UUID()
        let store = Storage(playing)
        store.loseCancellationReply = true
        let outcome = await playing.publishCommit(to: store)
        XCTAssertEqual(outcome, .unresolved)
        let retry = await playing.reconcileCommit(in: store)
        XCTAssertEqual(retry, .cancelled)
    }

    @MainActor func testReplacingAnAmbiguousReceiptDoesNotAuthoriseProgress() async {
        var playing = offer()
        playing.phase = .playing
        playing.receiver = UUID()
        let store = Storage(offer())
        let outcome = await playing.reconcileCommit(in: store)
        XCTAssertEqual(outcome, .unresolved)
        XCTAssertEqual(store.value.phase, .offered)
    }

    func testImmediateRetryAndReverseDoNotDisplaceAnotherReceiver() {
        let original = offer()
        XCTAssertTrue(original.replaceable(after: original.id, at: now))
        XCTAssertFalse(original.replaceable(after: UUID(), at: now))
        var commit = original
        commit.receiver = UUID()
        commit.phase = .committed
        XCTAssertFalse(commit.replaceable(after: nil, at: now))
        XCTAssertTrue(commit.replaceable(after: commit.id, at: now))
        XCTAssertNil(commit.cleaned(by: original, consumed: false))
        var other = commit
        other.receiver = UUID()
        XCTAssertNil(commit.cleaned(by: other, consumed: true))
        let consumed = commit.cleaned(by: commit, consumed: true)
        XCTAssertEqual(consumed?.phase, .committed)
        XCTAssertNil(consumed?.snapshot)
    }

    @MainActor func testUnacceptedCommitCanBeCancelledButCannotRetireSender() async throws {
        var playing = offer()
        playing.phase = .playing
        playing.receiver = UUID()
        var proposal = playing
        proposal.phase = .committed
        let store = Storage(proposal)
        let waiting = await playing.reconcileCommit(in: store, now: now)
        XCTAssertEqual(waiting, .unresolved)
        XCTAssertEqual(store.value, proposal)
        let stalled = Storage(proposal)
        let timedOut = await playing.reconcileCommit(in: stalled, now: now, cancelPending: true)
        XCTAssertEqual(timedOut, .cancelled)
        XCTAssertEqual(stalled.value.phase, .cancelled)
        let accepted = Storage(try XCTUnwrap(proposal.cleaned(by: playing, consumed: true)))
        let raced = await playing.reconcileCommit(in: accepted, now: now, cancelPending: true)
        XCTAssertEqual(raced, .committed)
        let cancelled = try XCTUnwrap(proposal.cleaned(by: playing, consumed: false))
        XCTAssertEqual(playing.decision(in: cancelled), .cancelled)
        let expired = await playing.reconcileCommit(in: store, now: playing.expires.addingTimeInterval(11))
        XCTAssertEqual(expired, .cancelled)
        XCTAssertEqual(store.value.phase, .cancelled)
    }

    func testReturnOfferPreservesOnlyTheMatchingDecision() throws {
        var proposal = offer()
        proposal.phase = .committed
        proposal.receiver = UUID()
        let receipt = try XCTUnwrap(proposal.cleaned(by: proposal, consumed: true))
        var returning = offer()
        returning.inheritReceipts(from: receipt)
        let decoded = try JSONDecoder().decode(DeviceHandoffRecord.self, from: JSONEncoder().encode(returning))
        XCTAssertEqual(proposal.decision(in: decoded), .committed)
        var wrong = proposal
        wrong.receiver = UUID()
        XCTAssertEqual(wrong.decision(in: decoded), .unresolved)
        XCTAssertNil(receipt.cleaned(by: proposal, consumed: false))
        returning.inheritReceipts(from: proposal)
        XCTAssertEqual(proposal.decision(in: returning), .cancelled)
    }

    func testLateClaimCleanupCannotReleaseAnotherReceiver() {
        let original = offer()
        var claim = original
        claim.phase = .claimed
        claim.receiver = UUID()
        var other = claim
        other.receiver = UUID()
        XCTAssertEqual(original.releasingClaim(claim), original)
        XCTAssertEqual(claim.releasingClaim(claim), original)
        XCTAssertNil(other.releasingClaim(claim))
        other.phase = .ready
        XCTAssertNil(other.releasingClaim(claim))
    }

    func testModerateReceiverClockSkewDoesNotHideOffer() {
        XCTAssertTrue(offer().live(at: now.addingTimeInterval(-15)))
        XCTAssertFalse(offer().live(at: now.addingTimeInterval(-120)))
    }
}
