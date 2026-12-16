import Foundation

/// A start worked out ahead of time, while Next Up shows, so the next
/// episode doesn't wait for it once the countdown ends.
///
/// What is prepared never starts anything on the server. For Emby and
/// Jellyfin it's the item's metadata and the PlaybackInfo answer: neither
/// opens a stream, starts a transcode or reports a play session. For Silo
/// it's the watch detail alone, because `/api/v1/playback/start` allocates a
/// server session that counts as playing.
///
/// A prepared start is used only by the start it was made for. Anything
/// that could change the answer drops it and the start asks again, as it
/// would have without one.
enum PlaybackStartPreparation {
    /// How long a prepared start is trusted. The countdown is seconds long;
    /// this only bounds a Next Up screen left open.
    static let maximumAge: TimeInterval = 300

    /// Where and for whom a start was prepared. Compared whole: a prepared
    /// start is only for the same episode, on the same server and profile,
    /// over the same network.
    struct Stamp: Equatable, Sendable {
        var contentId: String
        var provider: MediaServerProvider
        var profileId: String?
        /// The address the server is reached at, which moves when the device
        /// changes network (a local name only answers at home).
        var serverAddress: String?
        /// `ConnectionMonitor.pathGeneration`: steps on a move between kinds
        /// of network, and on going offline and coming back.
        var networkGeneration: Int
    }

    /// The choices a PlaybackInfo answer was negotiated for. A start reuses
    /// the answer only when it would send every one of them again.
    struct DecisionKey: Equatable, Sendable {
        var fileId: Int
        var startPosition: Double
        var audioOrdinal: Int?
        var subtitleIndex: Int?
        var burnInSubtitleIndex: Int?
        var quality: String?
        var bitrateKbps: Int?
    }

    enum Verdict: Equatable {
        case use
        /// Dropped; the reason is a fixed token for diagnostics.
        case discard(String)
    }

    /// Whether the start now wanted may use what was prepared.
    static func verdict(prepared: Stamp, preparedAt: TimeInterval, wanted: Stamp, now: TimeInterval) -> Verdict {
        guard prepared.contentId == wanted.contentId else { return .discard("episode") }
        guard prepared.provider == wanted.provider, prepared.profileId == wanted.profileId,
              prepared.serverAddress == wanted.serverAddress else { return .discard("server") }
        guard prepared.networkGeneration == wanted.networkGeneration else { return .discard("network") }
        let age = now - preparedAt
        guard age >= 0, age <= maximumAge else { return .discard("expired") }
        return .use
    }

    /// Which choice keeps a negotiated answer from being reused, or nil
    /// when the start would ask for the same thing. A fixed token for
    /// diagnostics.
    static func decisionChange(prepared: DecisionKey, wanted: DecisionKey) -> String? {
        if prepared.fileId != wanted.fileId { return "version" }
        if prepared.audioOrdinal != wanted.audioOrdinal { return "audio" }
        if prepared.subtitleIndex != wanted.subtitleIndex
            || prepared.burnInSubtitleIndex != wanted.burnInSubtitleIndex { return "subtitle" }
        if prepared.quality != wanted.quality || prepared.bitrateKbps != wanted.bitrateKbps { return "quality" }
        if prepared.startPosition != wanted.startPosition { return "position" }
        return nil
    }
}
