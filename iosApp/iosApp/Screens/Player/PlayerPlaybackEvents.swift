import Foundation

/// Posted the moment the final position has reached the server, so Home can
/// refresh without waiting for the rest of the session to wind down.
struct PlaybackProgressCommittedEvent {
    let contentIds: Set<String>
    /// The items that finished, with when each one did.
    let completions: [String: ContinuousClock.Instant]
}

extension Notification.Name {
    static let playbackProgressDidCommit = Notification.Name("playbackProgressDidCommit")
}

#if os(tvOS)
/// Posted once the final progress is saved and every detail page still in
/// memory for the items that played has reloaded.
struct TVPlaybackStateRefreshEvent {
    let refreshedContentIds: Set<String>
    /// The items that finished, with when each one did.
    let completions: [String: ContinuousClock.Instant]
}

extension Notification.Name {
    static let tvPlaybackStateDidRefresh = Notification.Name("tvPlaybackStateDidRefresh")
}
#endif
