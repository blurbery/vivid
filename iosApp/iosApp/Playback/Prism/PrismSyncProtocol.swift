import Foundation

/// The messages Prism participants exchange over `GroupSessionMessenger`.
///
/// Like `PrismTitle`, they carry nothing about anyone's server: playback
/// state is the canonical title, a position in seconds, a rate, a play or
/// pause flag and clock readings. Peers are named by an opaque per-session
/// token, never by an account.

/// A peer in a Prism session: SharePlay's per-session participant ID.
typealias PrismPeerID = String

/// Orders playback states across the group. A newer state has a higher
/// counter; two peers that act at once pick the same winner from the
/// origin, so every participant converges on the same state without a
/// leader.
struct PrismRevision: Codable, Hashable, Comparable, Sendable {
    var counter: UInt64
    var origin: PrismPeerID

    static let zero = PrismRevision(counter: 0, origin: "")

    static func < (lhs: PrismRevision, rhs: PrismRevision) -> Bool {
        if lhs.counter != rhs.counter { return lhs.counter < rhs.counter }
        return lhs.origin < rhs.origin
    }
}

/// The group's shared playback: what is playing, whether it plays, and
/// where. `position` held at `anchorTime` on the sender's clock, so a
/// receiver works out where playback is now from its estimate of that
/// clock.
struct PrismPlaybackState: Codable, Equatable, Sendable {
    var revision: PrismRevision
    var title: PrismTitle
    var isPlaying: Bool
    var position: Double
    var anchorTime: Double
    var rate: Double

    /// Where playback stands at `time` on the sender's clock.
    func position(atSenderTime time: Double) -> Double {
        guard isPlaying else { return position }
        return max(0, position + max(0, time - anchorTime) * rate)
    }
}

/// One Prism message on the wire.
struct PrismWireMessage: Codable, Equatable, Sendable {
    /// Raised when the protocol changes incompatibly; older peers ignore
    /// messages from newer ones rather than misreading them.
    static let currentVersion = 1

    enum Body: Codable, Equatable, Sendable {
        /// A peer that has just joined asks for the group's state.
        case hello
        /// The sender's view of the group's playback.
        case state(PrismPlaybackState)
        /// Clock probe: the sender's clock when it was sent.
        case ping(sentAt: Double)
        /// Reply to a ping: the ping's send time, and the replier's clock
        /// when the ping arrived and when the reply left.
        case pong(pingSentAt: Double, receivedAt: Double, repliedAt: Double)
    }

    var version: Int
    var body: Body

    init(_ body: Body, version: Int = PrismWireMessage.currentVersion) {
        self.version = version
        self.body = body
    }
}
