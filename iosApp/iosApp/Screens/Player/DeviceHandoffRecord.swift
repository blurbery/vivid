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

    func live(at now: Date, collectingCommit: Bool = false) -> Bool {
        let grace: TimeInterval = collectingCommit && (phase == .playing || phase == .committed) ? 10 : 0
        guard expires.addingTimeInterval(grace) > now, expires.timeIntervalSince(now) <= 120,
              phase != .cancelled, (phase == .offered) == (receiver == nil),
              let snapshot, !snapshot.contentId.isEmpty,
              snapshot.position.isFinite, snapshot.position >= 0,
              snapshot.speed.isFinite, snapshot.speed > 0 else { return false }
        return true
    }

    func accepts(_ update: Self, at now: Date) -> Bool {
        let collecting = phase == .playing && update.phase == .committed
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
    /// A committed receipt must survive cleanup, including when the sender is
    /// still resolving an uncertain network response. Only the receiver that
    /// consumed it clears the media identifiers.
    func cleaned(by participant: Self, consumed: Bool) -> Self? {
        guard id == participant.id,
              participant.receiver == nil || participant.receiver == receiver else { return nil }
        var result = self
        if phase == .committed {
            guard consumed, let receiver, participant.receiver == receiver else { return nil }
        } else {
            result.phase = .cancelled
        }
        result.snapshot = nil
        return result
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
            return .committed
        } catch {
            return await reconcileCommit(in: store)
        }
    }

    /// Only the matching receipt or a successful change-tag cancellation
    /// establishes ownership. A replacement offer cannot prove either outcome.
    @MainActor
    func reconcileCommit(in store: any DeviceHandoffStorage) async -> CommitOutcome {
        do {
            guard let latest = try await store.read(), latest.id == id,
                  latest.receiver == receiver, latest.expires == expires else { return .unresolved }
            if latest.phase == .committed { return .committed }
            if latest.phase == .cancelled { return .cancelled }
            guard latest == self, let cancelled = latest.cleaned(by: self, consumed: false)
            else { return .unresolved }
            try await store.save(cancelled)
            return .cancelled
        } catch {
            return .unresolved
        }
    }
}
