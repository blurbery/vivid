import Combine
import Foundation
import GroupActivities
import OSLog

/// Connects a `PrismSyncCoordinator` to a live SharePlay session: sends
/// its messages through `GroupSessionMessenger`, feeds it the messages
/// that arrive and the changing participant list, and reports when the
/// session ends.
@MainActor
final class PrismGroupSessionLink: PrismTransport {
    private nonisolated static let logger = Logger(subsystem: "com.blurbery.vivid", category: "Prism")

    let session: GroupSession<PrismActivity>
    let localPeerID: PrismPeerID
    private let messenger: GroupSessionMessenger
    private var participants: [PrismPeerID: Participant] = [:]
    private var receiveTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    weak var coordinator: PrismSyncCoordinator?
    /// The number of people in the session, this device included.
    var onParticipantCountChange: ((Int) -> Void)?
    /// Called once when the session is invalidated (ended by everyone, or
    /// left on this device).
    var onInvalidated: (() -> Void)?

    init(session: GroupSession<PrismActivity>) {
        self.session = session
        self.localPeerID = session.localParticipant.id.uuidString
        self.messenger = GroupSessionMessenger(session: session, deliveryMode: .reliable)
    }

    /// Starts relaying. Call before `session.join()`, so nothing that
    /// arrives as the session is joined is missed.
    func start() {
        participantsDidChange(session.activeParticipants)
        session.$activeParticipants
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                MainActor.assumeIsolated { self?.participantsDidChange(active) }
            }
            .store(in: &cancellables)
        session.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard case .invalidated = state else { return }
                MainActor.assumeIsolated { self?.invalidated() }
            }
            .store(in: &cancellables)
        let messenger = messenger
        receiveTask = Task { @MainActor [weak self] in
            for await (message, context) in messenger.messages(of: PrismWireMessage.self) {
                guard let self, !Task.isCancelled else { return }
                let peer = context.source.id.uuidString
                // A peer's message can arrive before this device's list of
                // participants has it; without it a reply would be dropped.
                if context.source.id != self.session.localParticipant.id, self.participants[peer] == nil {
                    self.participants[peer] = context.source
                }
                self.coordinator?.receive(message, from: peer)
            }
        }
    }

    func send(_ message: PrismWireMessage, to peer: PrismPeerID?) {
        let recipients: Participants
        if let peer {
            guard let participant = participants[peer] else { return }
            recipients = .only(participant)
        } else {
            // Sent even before this device's list of participants has
            // caught up: SharePlay knows who is in the session.
            recipients = .all
        }
        messenger.send(message, to: recipients) { error in
            if let error {
                Self.logger.debug("Prism message not sent: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Stops relaying without touching the session.
    func stop() {
        receiveTask?.cancel()
        receiveTask = nil
        cancellables.removeAll()
        onParticipantCountChange = nil
        onInvalidated = nil
        coordinator = nil
    }

    private func participantsDidChange(_ active: Set<Participant>) {
        var map: [PrismPeerID: Participant] = [:]
        for participant in active where participant.id != session.localParticipant.id {
            map[participant.id.uuidString] = participant
        }
        participants = map
        coordinator?.participantsChanged(Set(map.keys))
        // The local participant is in `activeParticipants` once joined; count
        // it either way so the pill never says nobody is watching.
        onParticipantCountChange?(map.count + 1)
    }

    private func invalidated() {
        let handler = onInvalidated
        onInvalidated = nil
        handler?()
    }
}
