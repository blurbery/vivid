import UIKit
import Observation

extension DeviceHandoffStore: DeviceHandoffStorage {}

@MainActor @Observable
final class DeviceHandoff {
    static let shared = DeviceHandoff()
    private var incoming: DeviceHandoffRecord?
    private var incomingScope: String?
    private var active: DeviceHandoffRecord?
    private var scope: String?
    private var sending = false
    private weak var player: PlayerViewModel?
    private var confirmed = false
    private var lastSent: UUID?
    private var replaceableID: UUID?
    private var publishing = false
    private var mountDeadline: ContinuousClock.Instant?
    // Keep the verdict independent of the player lifetime. A closing player
    // holds the outgoing bridge until it knows who owns the final write.
    private var decision: Task<Bool, Never>?

    func pendingProgressDecision(for model: PlayerViewModel) -> Task<Bool, Never>? {
        player === model ? decision : nil
    }
    func pendingPublication(for model: PlayerViewModel) -> Task<Void, Error>? {
        player === model && publishing ? task : nil
    }

    private var claimSubmitted = false
    private var attached = false
    private var task: Task<Void, Error>?
    private var timer: Task<Void, Never>?
    private var foreground: Bool { UIApplication.shared.applicationState == .active }
    var isSending: Bool { sending && active != nil }
    func blocksSenderSeek(_ model: PlayerViewModel) -> Bool {
        sending && publishing && player === model
    }

    var canCancel: Bool { isSending && !publishing }
    var offerID: UUID? {
        guard foreground, active == nil, incoming != nil, !TVSavedAccountStore.shared.selectionIsPending,
              incoming?.id != lastSent, incoming?.live(at: Date()) == true else { return nil }
        return incoming?.id
    }
    var offer: DeviceHandoffSnapshot? { offerID == nil ? nil : incoming?.snapshot }

    func canReveal(id: UUID) -> Bool {
        guard offerID == id, let incomingScope else { return false }
        return incomingScope == DeviceHandoffStore.scope()
    }

    func refresh() async {
        guard active == nil, foreground, let key = DeviceHandoffStore.scope() else {
            incoming = nil
            return
        }
        let record = try? await DeviceHandoffStore(scope: key).read()
        guard !Task.isCancelled, active == nil, foreground, DeviceHandoffStore.scope() == key else { return }
        incomingScope = key
        incoming = record?.phase == .offered && record?.live(at: Date()) == true ? record : nil
    }

    private func begin(_ record: DeviceHandoffRecord, key: String, sending: Bool) {
        incoming = nil
        active = record
        scope = key
        self.sending = sending
        confirmed = false
        claimSubmitted = false
        attached = false
        mountDeadline = nil
        timer = Task {
            while self.valid(record.id) {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            self.end(record.id)
        }
    }

    private func valid(_ id: UUID) -> Bool {
        // A receiver that has already acknowledged can collect a timely
        // commit after the offer expires. The sender never gets extra time.
        guard let active, active.id == id, let scope else { return false }
        return active.live(at: Date(), collectingCommit: !sending && active.phase == .playing)
            && foreground && scope == DeviceHandoffStore.scope()
    }

    func send(_ model: PlayerViewModel) {
        guard active == nil, foreground, let key = DeviceHandoffStore.scope(),
              let snapshot = model.handoffSnapshot(), let epoch = model.activeVividLoadEpoch else { return }
        let id = UUID()
        let offer = DeviceHandoffRecord(id: id, expires: Date().addingTimeInterval(60), snapshot: snapshot)
        lastSent = id
        begin(offer, key: key, sending: true)
        player = model
        task = Task {
            defer { end(id) }
            let store = DeviceHandoffStore(scope: key)
            var proposal = offer
            // A cleanup and an immediate retry may race on the same change
            // tag. Re-read on conflict, never displace another active offer.
            for attempt in 0...1 {
                let previous = try await store.read()
                guard valid(id), model.activeVividLoadEpoch == epoch,
                      model.handoffSnapshot()?.matches(snapshot) == true else { return }
                if previous == proposal { break }
                if let previous, !previous.replaceable(after: replaceableID, at: Date()) { return }
                if let previous { proposal.inheritReceipts(from: previous) }
                do {
                    try await store.save(proposal)
                    break
                } catch where attempt == 0 { continue }
            }
            var last = proposal
            while valid(id) {
                try await Task.sleep(for: .seconds(1))
                guard let next = try await store.read(), valid(id), model.activeVividLoadEpoch == epoch,
                      let current = model.handoffSnapshot(allowBuffering: true), current.matches(snapshot) else { return }
                if next == last { continue }
                guard last.accepts(next, at: Date()) else { return }
                var reply = next
                switch next.phase {
                case .claimed:
                    reply.phase = .ready
                    reply.snapshot = current
                    do {
                        try await store.save(reply)
                    } catch {
                        // A withdrawing receiver may have released its claim.
                        // Follow the winning change tag instead of cancelling
                        // an offer that another receiver can still claim.
                        guard let latest = try await store.read(), valid(id) else { return }
                        if latest == proposal || proposal.accepts(latest, at: Date()) { continue }
                        guard latest == reply || reply.accepts(latest, at: Date()) else { return }
                    }
                    last = reply
                case .playing:
                    model.beginHandoffDrain()
                    await model.naturalEndProgressTask?.value
                    await model.sessionBridge.drainHandoffProgress()
                    guard valid(id), model.activeVividLoadEpoch == epoch,
                          model.handoffSnapshot(allowBuffering: true)?.matches(snapshot) == true else { return }
                    // Do not run timeout/cancellation cleanup during the
                    // irreversible write. Wait for receiver acceptance before
                    // retiring this load, even when the proposal was saved.
                    publishing = true
                    let verdict = Task { @MainActor () -> DeviceHandoffRecord.CommitOutcome in
                        var outcome = await next.publishCommit(to: store)
                        // An evicted receipt or a different profile may never
                        // yield a verdict. Neither side may write by default.
                        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                        var delay = 400
                        while outcome == .unresolved {
                            try? await Task.sleep(for: .milliseconds(delay))
                            guard DeviceHandoffStore.scope() == key else { return .unresolved }
                            if ContinuousClock.now >= deadline {
                                // Compete with acceptance on the same change tag.
                                // Only a confirmed cancellation can resume writes.
                                let final = await next.reconcileCommit(in: store, cancelPending: true)
                                if final == .unresolved, let latest = try? await store.read() {
                                    return next.decision(in: latest)
                                }
                                return final
                            }
                            delay = min(delay * 2, 2_000)
                            guard self.foreground else { continue }
                            outcome = await next.reconcileCommit(in: store)
                        }
                        return outcome
                    }
                    decision = Task { await verdict.value == .cancelled }
                    let outcome = await verdict.value
                    decision = nil
                    publishing = false
                    guard outcome != .cancelled else { return }
                    // An unknown owner must not overwrite a possible receipt.
                    end(id, success: outcome == .committed, uncertain: outcome == .unresolved)
                    if model.activeVividLoadEpoch == epoch, !model.isDisposed {
                        model.finishHandoff()
                    }
                    return
                default: return
                }
            }
        }
    }

    func receive(_ router: AppRouter) {
        guard let id = offerID, canReveal(id: id), router.canReceiveHandoff, let record = incoming, let key = incomingScope,
              router.authState == .authenticated, router.presentedPlayer == nil, !router.isLiveFullScreen else { return }
        // The viewer accepted the offer now. The player opens only once the
        // other device answers, so this moment is what a hold on playback
        // that begins meanwhile is judged against.
        let acceptedAt = VividPlaybackHold.shared.viewerStamp()
        // A call while the other device answers holds the player to come.
        let awaited = VividPlaybackHold.shared.awaitPlayer()
        var claim = record
        claim.receiver = UUID()
        claim.phase = .claimed
        begin(claim, key: key, sending: false)
        task = Task {
            defer {
                VividPlaybackHold.shared.stopAwaitingPlayer(awaited)
                end(id)
            }
            let store = DeviceHandoffStore(scope: key)
            guard try await store.read() == record, valid(id), router.canReceiveHandoff else { return }
            claimSubmitted = true
            try await store.save(claim)
            var last = claim
            while valid(id) {
                try await Task.sleep(for: .seconds(1))
                let update: DeviceHandoffRecord?
                do { update = try await store.read() }
                catch where last.phase == .playing { continue }
                guard let next = update, valid(id), router.authState == .authenticated else { return }
                if attached && player == nil { return }
                if !attached, let mountDeadline, ContinuousClock.now >= mountDeadline { return }
                if last.phase == .claimed && !router.canReceiveHandoff { return }
                if let player, player.error != nil || player.isDisposed { return }
                if next == last {
                    if last.phase == .ready && confirmed {
                        guard player?.handoffStillPlaying(id) == true else { return }
                        last.phase = .playing
                        active = last
                        // A lost acknowledgement reply may already have
                        // reached the sender. Resolve it on the next read:
                        // playing or committed is valid, ready is a failed write.
                        try? await store.save(last)
                    }
                    continue
                }
                guard last.accepts(next, at: Date(), publishedAt: store.modifiedAt) else { return }
                switch next.phase {
                case .ready:
                    guard router.canReceiveHandoff, let item = next.snapshot else { return }
                    mountDeadline = ContinuousClock.now.advanced(by: .seconds(5))
                    active = next
                    last = next
                    router.presentPlayer(contentId: item.contentId, fileId: item.fileId,
                                         audioTrackIndex: item.audioTrackIndex,
                                         subtitleTrackIndex: item.subtitleTrackIndex,
                                         resumePosition: item.position, handoffID: id,
                                         viewerStart: acceptedAt)
                case .committed:
                    guard let player, attached, player.handoffStillPlaying(id),
                          let receipt = next.cleaned(by: last, consumed: true) else { return }
                    // This is the receiver's final decision. A lost reply may
                    // mean the sender has already seen the receipt.
                    publishing = true
                    let participant = last
                    let verdict = Task { @MainActor in
                        do {
                            try await store.save(receipt)
                            return true
                        } catch {
                            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                            while true {
                                try? await Task.sleep(for: .milliseconds(500))
                                guard DeviceHandoffStore.scope() == key else { return false }
                                if ContinuousClock.now >= deadline {
                                    // The receipt may have landed before a lost reply or suspension.
                                    guard let latest = try? await store.read() else { return false }
                                    return participant.decision(in: latest) == .committed
                                }
                                guard self.foreground,
                                      let latest = try? await store.read() else { continue }
                                switch participant.decision(in: latest) {
                                case .committed: return true
                                case .cancelled: return false
                                case .unresolved:
                                    guard latest == next,
                                          let cancelled = latest.cleaned(by: participant, consumed: false),
                                          (try? await store.save(cancelled)) != nil else { continue }
                                    return false
                                }
                            }
                        }
                    }
                    decision = verdict
                    let accepted = await verdict.value
                    decision = nil
                    publishing = false
                    guard accepted, !player.isDisposed else { return }
                    player.completeHandoff()
                    end(id, success: true)
                    return
                default: return
                }
            }
        }
    }

    func attach(_ model: PlayerViewModel, id: UUID) -> Bool {
        guard valid(id), !sending, player == nil, active?.phase == .ready,
              let mountDeadline, ContinuousClock.now < mountDeadline,
              let snapshot = active?.snapshot else { return false }
        player = model
        attached = true
        model.acceptHandoff(snapshot, requestID: id)
        return true
    }

    func confirm(_ model: PlayerViewModel, requestID: UUID) {
        if valid(requestID), !sending, player === model { confirmed = true }
    }

    func closed(_ model: PlayerViewModel) {
        guard player === model else { return }
        if !sending { player = nil }
        cancel()
    }

    func cancel(id: UUID) { end(id) }

    func cancelSender(_ model: PlayerViewModel) {
        if sending && player === model { cancel() }
    }

    func cancel() {
        if let id = active?.id { end(id) }
    }

    private func end(_ id: UUID, success: Bool = false, uncertain: Bool = false) {
        guard !publishing, let record = active, record.id == id, let scope else { return }
        timer?.cancel()
        let pending = task
        task?.cancel()
        task = nil
        timer = nil
        active = nil
        if sending { player?.endHandoffDrain(transferred: success || uncertain) }
        if !success && !sending { player?.abandonHandoff() }
        player = nil
        if uncertain { return }
        if success {
            if !sending { replaceableID = id }
            return
        }
        if !sending && !claimSubmitted { return }
        if sending { replaceableID = id }
        Task {
            // Let an in-flight save settle before inspecting its result.
            _ = await pending?.result
            let store = DeviceHandoffStore(scope: scope)
            for attempt in 0..<4 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(400)) }
                do {
                    guard let latest = try await store.read() else { return }
                    let cleaned = record.phase == .claimed
                        ? latest.releasingClaim(record) : latest.cleaned(by: record, consumed: false)
                    guard let cleaned else { return }
                    try await store.save(cleaned)
                    return
                } catch { continue }
            }
        }
    }
}
