import Foundation

struct DeviceHandoffSnapshot: Codable, Equatable, Sendable {
    let contentId: String
    let fileId: Int
    let sourceID: String?
    let position: Double
    let speed: Double
    let audioTrackIndex: Int?
    let subtitleTrackIndex: Int?

    func permitsEdition(content: String, selected: Int, available: [Int], duration: Double?) -> Bool {
        contentId == content && fileId == selected && available.filter { $0 == fileId }.count == 1
            && position.isFinite && position >= 0
            && (duration.map { $0 <= 0 || position < $0 } ?? true)
    }

    func permitsNativeSources(_ sources: [String], numberID: (String) -> Int) -> Bool {
        guard let sourceID, !sourceID.isEmpty else { return false }
        return sources.filter { numberID($0) == fileId } == [sourceID]
    }

    func matches(_ other: Self) -> Bool {
        contentId == other.contentId && fileId == other.fileId && sourceID == other.sourceID
            && speed == other.speed && audioTrackIndex == other.audioTrackIndex
            && subtitleTrackIndex == other.subtitleTrackIndex
    }
}

/// A single private record per profile. Every transition requires the previous
/// CloudKit change tag, so two devices cannot both win the same offer.
struct DeviceHandoffRecord: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable { case offered, claimed, ready, playing, committed, cancelled }
    let id: UUID
    let expires: Date
    var phase: Phase = .offered
    var receiver: UUID?
    var snapshot: DeviceHandoffSnapshot?

    // Keep recent decisions across immediate return offers. Never retain
    // content, tracks or positions in the receipts.
    struct Receipt: Codable, Equatable, Sendable {
        let id: UUID
        let receiver: UUID
        let accepted: Bool
    }
    var receipts: [Receipt]?

    mutating func inheritReceipts(from previous: Self) {
        var history = previous.receipts ?? []
        if let receiver = previous.receiver {
            history.append(Receipt(id: previous.id, receiver: receiver,
                                   accepted: previous.phase == .committed && previous.snapshot == nil))
        }
        receipts = Array(history.suffix(32))
    }

    func live(at now: Date, collectingCommit: Bool = false) -> Bool {
        let grace: TimeInterval = collectingCommit && (phase == .playing || phase == .committed) ? 10 : 0
        guard expires.addingTimeInterval(grace) > now, expires.timeIntervalSince(now) <= 120,
              phase != .cancelled, (phase == .offered) == (receiver == nil),
              let snapshot, !snapshot.contentId.isEmpty,
              snapshot.position.isFinite, snapshot.position >= 0,
              snapshot.speed.isFinite, snapshot.speed > 0 else { return false }
        return true
    }

    func accepts(_ update: Self, at now: Date, publishedAt: Date? = nil) -> Bool {
        let collecting = phase == .playing && update.phase == .committed
        // Grace is for collecting an existing proposal, never for publishing one.
        if collecting, (publishedAt ?? now) >= expires { return false }
        guard id == update.id, expires == update.expires,
              live(at: now, collectingCommit: collecting), update.live(at: now, collectingCommit: collecting),
              let proposed = update.snapshot, snapshot?.matches(proposed) == true,
              receiver == nil || receiver == update.receiver else { return false }
        switch (phase, update.phase) {
        case (.offered, .claimed), (.ready, .playing), (.playing, .committed):
            return snapshot == update.snapshot
        case (.claimed, .ready):
            return true
        default:
            return false
        }
    }
}

@MainActor
protocol DeviceHandoffStorage {
    func read() async throws -> DeviceHandoffRecord?
    func save(_ record: DeviceHandoffRecord) async throws
}

extension DeviceHandoffRecord {
    /// A commit containing a snapshot is only a proposal. Its receiver
    /// accepts by clearing the snapshot with the same CloudKit change tag.
    /// The resulting receipt is immutable until carried into a later offer.
    func cleaned(by participant: Self, consumed: Bool) -> Self? {
        guard id == participant.id,
              participant.receiver == nil || participant.receiver == receiver else { return nil }
        var result = self
        if phase == .committed {
            guard snapshot != nil, let receiver, participant.receiver == receiver else { return nil }
        } else if consumed { return nil }
        if !consumed { result.phase = .cancelled }
        result.snapshot = nil
        return result
    }

    /// Fence a claim whose reply was lost. A same-value write on an
    /// unclaimed offer invalidates the original pending save's change tag.
    func releasingClaim(_ claim: Self) -> Self? {
        guard id == claim.id, claim.phase == .claimed, claim.receiver != nil else { return nil }
        if phase == .offered && receiver == nil { return self }
        guard receiver == claim.receiver else { return nil }
        if phase == .claimed {
            var offer = self
            offer.phase = .offered
            offer.receiver = nil
            return offer
        }
        return cleaned(by: claim, consumed: false)
    }

    func replaceable(after local: UUID?, at now: Date) -> Bool {
        id == local || !live(at: now, collectingCommit: true)
    }

    enum CommitOutcome: Equatable {
        case committed, cancelled, unresolved
    }

    /// Publish once. A lost reply is not proof that the write failed.
    @MainActor
    func publishCommit(to store: any DeviceHandoffStorage) async -> CommitOutcome {
        guard phase == .playing, receiver != nil else { return .unresolved }
        var commit = self
        commit.phase = .committed
        do {
            try await store.save(commit)
            return .unresolved
        } catch {
            return await reconcileCommit(in: store)
        }
    }

    func decision(in latest: Self) -> CommitOutcome {
        if latest.id != id {
            guard let receipt = latest.receipts?.last(where: { $0.id == id && $0.receiver == receiver })
            else { return .unresolved }
            return receipt.accepted ? .committed : .cancelled
        }
        guard latest.receiver == receiver, latest.expires == expires else { return .unresolved }
        if latest.phase == .committed && latest.snapshot == nil { return .committed }
        return latest.phase == .cancelled ? .cancelled : .unresolved
    }

    /// Sender and receiver compete on the same change tag at expiry.
    /// Only the winning write establishes who can report progress.
    @MainActor
    func reconcileCommit(in store: any DeviceHandoffStorage, now: Date = Date(), cancelPending: Bool = false) async -> CommitOutcome {
        do {
            guard let latest = try await store.read() else { return .unresolved }
            let outcome = decision(in: latest)
            guard outcome == .unresolved, latest.id == id, latest.receiver == receiver,
                  latest.expires == expires, latest.snapshot == snapshot else { return outcome }
            if !cancelPending && latest.phase == .committed && latest.live(at: now, collectingCommit: true) {
                return .unresolved
            }
            guard latest == self || latest.phase == .committed,
                  let cancelled = latest.cleaned(by: self, consumed: false) else { return .unresolved }
            try await store.save(cancelled)
            return .cancelled
        } catch {
            return .unresolved
        }
    }
}
