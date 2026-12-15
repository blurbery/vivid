import Foundation
import GroupActivities

/// Prism's SharePlay activity: watching one title together, each person
/// playing it from their own Silo, Emby or Jellyfin server.
///
/// The activity is all SharePlay sends when a session starts, and it holds
/// only the canonical `PrismTitle` and a random session ID. No server
/// address, login, token or server item ID is ever part of it.
struct PrismActivity: GroupActivity, Hashable, Sendable {
    static let activityIdentifier = "com.blurbery.vivid.prism"

    /// A random ID for this watch session, so a new session for the same
    /// title isn't mistaken for the old one.
    var sessionID: UUID
    var title: PrismTitle

    init(title: PrismTitle, sessionID: UUID = UUID()) {
        self.sessionID = sessionID
        self.title = title.sanitised()
    }

    var metadata: GroupActivityMetadata {
        var metadata = GroupActivityMetadata()
        metadata.type = .watchTogether
        metadata.title = title.displayName
        metadata.subtitle = String(localized: "Watch with Prism", comment: "Prism: the SharePlay activity's subtitle")
        #if os(iOS)
        // Lets someone on an iPhone or iPad move the session to an Apple
        // TV, which runs Vivid's own copy of the same activity.
        metadata.supportsContinuationOnTV = true
        #endif
        return metadata
    }
}
