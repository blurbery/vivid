import Foundation

/// Saves a set-up, on every device. The store can turn one down: another
/// device may have added the tenth channel, or this one, or removed the
/// channel being edited, since the set-up opened. So the page asks for the
/// result before it says anything worked or closes.
@MainActor
enum LiveSetupSave {
    enum Refusal: Error, Equatable {
        /// All ten places have been taken meanwhile.
        case full
        /// It's a channel already.
        case alreadyAdded
        /// It can't be saved: the channel being edited has gone, or the
        /// account or profile has changed.
        case unavailable

        /// What the set-up says, still open with everything that was chosen.
        func words(for draft: LiveDraft) -> String {
            switch self {
            case .full: String(localized: "Live is full. Remove a channel to add another.")
            case .alreadyAdded: String(localized: "In Live")
            case .unavailable:
                draft.editing == nil
                    ? String(localized: "\(draft.candidate.name) couldn’t be added to Live")
                    : String(localized: "This channel couldn’t be loaded.")
            }
        }
    }

    /// Adds the channel, or updates the one being edited.
    static func save(_ draft: LiveDraft, options: LiveOptions, in store: LiveStore) -> Result<LiveChannel, Refusal> {
        if let editing = draft.editing {
            guard store.channel(editing.id) != nil else { return .failure(.unavailable) }
            store.update(editing.id, options: options)
            return store.channel(editing.id).map { .success($0) } ?? .failure(.unavailable)
        }
        if let channel = store.add(draft, options: options) { return .success(channel) }
        if store.contains(draft.candidate.source) { return .failure(.alreadyAdded) }
        return .failure(store.isFull ? .full : .unavailable)
    }
}
