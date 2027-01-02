import Foundation

/// A recording on the viewer's own Dispatcharr server, as the server tells of
/// it. The server makes it and keeps it. Nothing of it is kept on the device.
struct LiveRecording: Identifiable, Hashable, Sendable {
    enum State: Hashable, Sendable {
        /// Still to come.
        case scheduled
        case recording
        /// It's over, and the server is still making its file.
        case finishing
        case recorded
        /// It was stopped, or cut short, and there's something to watch.
        case stoppedEarly
        /// Nothing came of it.
        case failed

        var canBeWatched: Bool { self == .recorded || self == .stoppedEarly }
    }

    /// The server's own number for it.
    let id: Int
    /// The channel's number, which is what a playlist from the same server
    /// calls its stream (`LiveBroadcast.streamID`).
    let channel: Int
    /// With whatever the server adds before and after.
    let start: Date
    let end: Date
    /// What the guide said was on, without that. Nil when it was recorded by
    /// the clock.
    var programme: LiveRecordedProgramme?
    var state: State
    /// Which connection it came by (`LiveRecordings.connection`). Anything kept from an
    /// earlier one, as a question on the screen can be, is never acted on.
    var connection = 0

    /// What's shown of it goes by its programme where it has one.
    var shownStart: Date { programme?.start ?? start }
    var shownEnd: Date { programme?.end ?? end }

    /// A guide's times can shift by a few seconds from one reading to the next.
    private static let slack: TimeInterval = 30

    /// Whether this is the recording of a programme on that channel. By its
    /// programme's own times, so what the server adds on either side never
    /// marks the one before or after it.
    func covers(channel: Int, start: Date, end: Date) -> Bool {
        guard channel == self.channel else { return false }
        if let programme {
            return abs(programme.start.timeIntervalSince(start)) <= Self.slack && abs(programme.end.timeIntervalSince(end)) <= Self.slack
        }
        // By the clock: whatever it has most of.
        let shared = min(end, self.end).timeIntervalSince(max(start, self.start))
        return shared > end.timeIntervalSince(start) / 2
    }

    /// Whether the server means the same one by it. A server that was set up
    /// again, or another one, can use the number for something else.
    func isSame(as other: Self) -> Bool { id == other.id && channel == other.channel && abs(start.timeIntervalSince(other.start)) <= 120 }

    /// Whether it's recording that channel at this moment.
    func isRecording(channel: Int) -> Bool { self.channel == channel && state == .recording }
}

struct LiveRecordedProgramme: Hashable, Sendable {
    var title: String
    var subtitle: String?
    var overview: String?
    var start: Date
    var end: Date
}

/// What to ask the server to record.
struct LiveRecordingOrder: Hashable, Sendable {
    var channel: Int
    var start: Date
    var end: Date
    /// Nil to record by the clock.
    var programme: LiveRecordedProgramme?
}

/// What a user on the server may do with recordings.
enum LiveRecordingAccess: String, Codable, Hashable, Sendable {
    case none, watch, record
}

/// How the server knows Vivid: an API key, which it gives to a user. It's in
/// the Keychain, and sent in a header and never in an address.
struct LiveRecordingLogin: Hashable, Sendable {
    /// Scheme, host and port, with no path.
    var server: URL
    var key: String
}

enum LiveRecordingError: Error, Hashable, Sendable {
    /// The username, password or key isn't right, or the key was replaced.
    case wrongLogin
    /// The user can sign in, and may not do this.
    case notAllowed
    /// The server doesn't take this from where the device is.
    case blockedNetwork
    /// Too many tries. The server says no to all of them for about a minute.
    case tooMany
    case unreachable
    /// It answered on https with a certificate this device doesn't trust.
    case untrusted
    /// Something answered, such as another sign-in page, and it isn't
    /// Dispatcharr.
    case notDispatcharr
    /// Standard users can't record on a server older than this.
    case tooOld(String)
    /// The channel or the recording has gone from the server.
    case gone
    /// It was over before the server heard of it.
    case over
    /// It was going to be cancelled, and is recording or done by now.
    case begun
    /// The server had a fault, or said something nobody expects.
    case fault
}

/// That a playlist can record, and as whom. It's saved with the playlist, and
/// the key is in the Keychain. Both reach the person's other devices.
struct LiveRecordingLink: Codable, Hashable, Sendable {
    /// Scheme, host and port.
    var server: URL
    /// Who the key belongs to, which Settings shows.
    var user: String
    var access: LiveRecordingAccess
    /// The key can change the whole server.
    var isAdmin = false
    /// The server no longer takes the key.
    var needsSignIn = false

    func isSame(as other: Self?) -> Bool {
        guard var other else { return false }
        other.needsSignIn = needsSignIn
        return self == other
    }
}
