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
    private var attached = false
    private var task: Task<Void, Error>?
    private var timer: Task<Void, Never>?
    private var foreground: Bool { UIApplication.shared.applicationState == .active }
    var isSending: Bool { sending && active != nil }
    var offerID: UUID? {
        guard foreground, active == nil, incoming != nil, !TVSavedAccountStore.shared.showsSelector,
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
        attached = false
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
            // A cleanup and an immediate retry may race on the same change
            // tag. Re-read on conflict, never displace another active offer.
            for attempt in 0...1 {
                let previous = try await store.read()
                guard valid(id), model.activeVividLoadEpoch == epoch,
                      model.handoffSnapshot()?.matches(snapshot) == true else { return }
                if previous == offer { break }
                if let previous, !previous.replaceable(after: replaceableID, at: Date()) { return }
                do {
                    try await store.save(offer)
                    break
                } catch where attempt == 0 { continue }
            }
            var last = offer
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
                    try await store.save(reply)
                    last = reply
                case .playing:
                    model.handoffDraining = true
                    model.progressTask?.cancel()
                    await model.naturalEndProgressTask?.value
                    await model.sessionBridge.drainHandoffProgress()
                    guard valid(id), model.activeVividLoadEpoch == epoch,
                          model.handoffSnapshot(allowBuffering: true)?.matches(snapshot) == true else { return }
                    // Do not run timeout/cancellation cleanup during the
                    // irreversible write. A successful commit owns playback
                    // even if the original player buffers during that await.
                    publishing = true
                    var outcome = await next.publishCommit(to: store)
                    // The receiver has already demonstrated advancing playback.
                    // Keep the original clock running without progress writes
                    // during an outage. Never publish a second commit.
                    var delay = 400
                    while outcome == .unresolved, !model.isDisposed,
                          model.activeVividLoadEpoch == epoch, !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(delay))
                        delay = min(delay * 2, 10_000)
                        guard !model.isDisposed, model.activeVividLoadEpoch == epoch,
                              !Task.isCancelled else { break }
                        guard foreground, DeviceHandoffStore.scope() == key else { continue }
                        outcome = await next.reconcileCommit(in: store)
                    }
                    publishing = false
                    guard outcome != .cancelled else { return }
                    // A closed or replaced load must never restart its timer.
                    // Only retire the exact load whose commit was confirmed.
                    end(id, success: true)
                    if outcome == .committed, model.activeVividLoadEpoch == epoch, !model.isDisposed {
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
              router.authState == .authenticated, router.presentedPlayer == nil else { return }
        var claim = record
        claim.receiver = UUID()
        claim.phase = .claimed
        begin(claim, key: key, sending: false)
        task = Task {
            defer { end(id) }
            let store = DeviceHandoffStore(scope: key)
            guard try await store.read() == record, valid(id), router.canReceiveHandoff else { return }
            try await store.save(claim)
            var last = claim
            var mountDeadline: ContinuousClock.Instant?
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
                guard last.accepts(next, at: Date()) else { return }
                switch next.phase {
                case .ready:
                    guard router.canReceiveHandoff, let item = next.snapshot else { return }
                    mountDeadline = ContinuousClock.now.advanced(by: .seconds(5))
                    active = next
                    last = next
                    router.presentPlayer(contentId: item.contentId, fileId: item.fileId,
                                         audioTrackIndex: item.audioTrackIndex,
                                         subtitleTrackIndex: item.subtitleTrackIndex,
                                         resumePosition: item.position, handoffID: id)
                case .committed:
                    guard let player, attached else { return }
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

    private func end(_ id: UUID, success: Bool = false) {
        guard !publishing, let record = active, record.id == id, let scope else { return }
        timer?.cancel()
        task?.cancel()
        task = nil
        timer = nil
        active = nil
        if sending, let player, player.handoffDraining {
            player.handoffDraining = false
            if !success && !player.isDisposed { player.startProgressReporting() }
        }
        if !success && !sending { player?.abandonHandoff() }
        player = nil
        if success && sending { return }
        if sending || success { replaceableID = id }
        Task {
            let store = DeviceHandoffStore(scope: scope)
            guard let latest = try? await store.read(),
                  let cleaned = latest.cleaned(by: record, consumed: success) else { return }
            try? await store.save(cleaned)
        }
    }
}
