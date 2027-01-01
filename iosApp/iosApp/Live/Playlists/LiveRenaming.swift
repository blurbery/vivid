import Foundation

/// A playlist's category or channel whose name the viewer is about to change: what the
/// box or the keyboard opens with, and what a save is checked against, as
/// it can go, or be another account's, while that's open.
struct LiveRenaming: Hashable, Sendable {
    enum Subject: Hashable, Sendable {
        case category(playlistID: String, groupID: String)
        /// By its ID.
        case channel(id: String)
    }

    let subject: Subject
    /// What it goes by now.
    let name: String
    /// What it goes by without a name of the viewer's. For a channel that
    /// carries an event it's the channel's short name.
    let ownName: String
    /// What the playlist that calls it that is named.
    let playlist: String
    let scope: LiveScope?
    /// Whose numbers they are. Not to be shown.
    let account: String

    var isCategory: Bool { if case .category = subject { true } else { false } }
}
