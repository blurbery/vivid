import Foundation

/// The words recording uses on every device. They always say where a recording
/// is: on the viewer's server, and never on the device. Pausing and catch-up
/// have words of their own and never these.
enum LiveRecordingText {
    static let symbol = "record.circle"
    static let stopSymbol = "stop.circle"
    static let cancelSymbol = "xmark.circle"

    static var record: String { String(localized: "Record on Server", comment: "Live: asks the viewer's own server to record a programme. In a channel's hold menu") }
    static var stop: String { String(localized: "Stop Recording", comment: "Live: ends a recording on the viewer's own server. What there is of it is kept") }
    static var cancel: String { String(localized: "Cancel Recording", comment: "Live: a programme that was going to be recorded on the viewer's own server won't be") }
    static var delete: String { String(localized: "Delete Recording", comment: "Live > Recordings: takes a recording off the viewer's own server") }
    static var fromStart: String { String(localized: "Play from Start", comment: "Live > Recordings: plays one from its beginning and not from where it was left") }
    /// Whose they are, under the list's title.
    static func onServer(_ playlists: [String]) -> String {
        String(localized: "On your \(playlists.formatted(.list(type: .and))) server", comment: "Live > Recordings: where they are kept. The placeholder is the playlist's name, such as On your Harbour TV server")
    }
    static var recordings: String { String(localized: "Recordings", comment: "Live: the recordings on the viewer's own server. A row in the sidebar, and the title of its list") }
    static var isRecording: String { String(localized: "Recording", comment: "Live, spoken by VoiceOver: this is being recorded on the viewer's own server") }
    static var isScheduled: String { String(localized: "Will be recorded", comment: "Live, spoken by VoiceOver: this is going to be recorded on the viewer's own server") }

    /// Under Record on Server and its opposites: which programme a press is
    /// about.
    static func subject(_ programme: LiveProgramme, now: Date) -> String { subject(programme.title.title, programme.start, programme.end, now: now) }

    static func subject(_ title: String, _ start: Date, _ end: Date, now: Date) -> String {
        let when = start > now ? start.formatted(date: .omitted, time: .shortened)
            : String(localized: "Until \(end.formatted(date: .omitted, time: .shortened))", comment: "Live: when what's on ends, such as Until 8:15 pm")
        return "\(when) · \(title)"
    }

    /// How long to record for, where nothing says what's on.
    static let lengths = [30, 60, 120, 180]
    static func length(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// What a recording is called: by its programme, or its channel.
    @MainActor
    static func title(_ recording: LiveRecording, in playlistID: String, _ store: LivePlaylistStore) -> String {
        if let title = recording.programme?.title { return title }
        return store.broadcast("\(LiveBroadcast.prefix)\(playlistID).\(recording.channel)").map(store.name) ?? recordings
    }

    /// The short note once it's done, or why it wasn't.
    static func note(_ outcome: LiveRecordings.Outcome) -> String {
        switch outcome {
        case .recording(let title): String(localized: "Recording \(title) on your server", comment: "Live: a short note once recording has begun. The placeholder is the programme")
        case .scheduled(let title): String(localized: "\(title) will be recorded on your server", comment: "Live: a short note once a later programme is set to record. The placeholder is the programme")
        case .stopped(let title): String(localized: "\(title) stopped. What was recorded is kept.", comment: "Live: a short note once a recording is stopped. The placeholder is the programme")
        case .cancelled(let title): String(localized: "\(title) won’t be recorded", comment: "Live: a short note once a later recording is cancelled. The placeholder is the programme")
        case .deleted(let title): String(localized: "\(title) deleted from your server", comment: "Live: a short note once a recording is deleted. The placeholder is the programme")
        case .failed(let problem): failure(problem)
        }
    }

    static func failure(_ problem: LiveRecordingError) -> String {
        switch problem {
        case .wrongLogin: String(localized: "Your server no longer accepts this connection. Connect again in Settings, under Live.", comment: "Live recording: the server refused the key")
        case .notAllowed: String(localized: "This user can’t do that. An admin can change DVR Access to Manage.", comment: "Live recording: DVR Access and Manage are Dispatcharr's own words")
        case .blockedNetwork: String(localized: "Your server doesn’t allow this from your network. Check Network Access in Dispatcharr.", comment: "Live recording: Network Access is Dispatcharr's own name for a setting")
        case .tooMany: String(localized: "Too many tries. Wait a minute, then try again.", comment: "Live recording: the server is refusing sign-ins for now")
        case .unreachable: String(localized: "Couldn’t reach your server. Try again in a minute.", comment: "Live recording")
        case .untrusted: String(localized: "Your server’s certificate isn’t trusted on this device.", comment: "Live recording")
        case .notDispatcharr: String(localized: "That address didn’t answer as Dispatcharr. If there’s a sign-in page in front of it, use an address that goes straight to the server.", comment: "Live recording")
        case .tooOld(let version): String(localized: "Recording needs Dispatcharr 0.30 or later. This server has \(version).", comment: "Live recording: the placeholder is a version number")
        case .gone: String(localized: "That’s no longer on your server.", comment: "Live recording: the channel or the recording has gone")
        case .begun: String(localized: "That recording has already started, so it wasn’t cancelled.", comment: "Live recording: it began or ended while the menu with Cancel Recording was open")
        case .over: String(localized: "That programme is over.", comment: "Live recording: it ended before it could be recorded")
        case .fault: String(localized: "Your server couldn’t do that. Try again in a minute.", comment: "Live recording")
        }
    }
}

/// What a channel's hold menu offers about recording one programme. The same
/// rows on every device.
enum LiveRecordingOffer: Hashable, Sendable {
    /// On the connection there was as it was offered.
    case record(LiveBroadcast, LiveProgramme, by: Int)
    /// Nothing says what's on, so a length is chosen next.
    case recordFor(LiveBroadcast, by: Int)
    case length(LiveBroadcast, minutes: Int, by: Int)
    case stop(LiveBroadcast, LiveRecording)
    case cancel(LiveBroadcast, LiveRecording)

    /// For the programme that was held, or what's on now. Nil where this
    /// playlist can't record, and for something that's over.
    @MainActor
    static func offer(for channelID: String, _ held: LiveProgramme? = nil, store: LivePlaylistStore = .shared, recordings: LiveRecordings = .shared,
                      now: Date = Date()) -> LiveRecordingOffer? {
        guard let channel = store.broadcast(channelID), !channel.isHeading, recordings.canRecord(channel.playlistID) else { return nil }
        let programme = held ?? store.guide.programme(channelID, at: now)
        // A server with no guide for a channel fills it with its name.
        let isKnown = programme.map { !$0.isFiller && $0.title.title != channel.name } ?? false
        // Later, it's that time and never what's on now.
        if let held, held.start > now, !isKnown, recordings.recording(of: channel, from: held.start, to: held.end) == nil {
            return held.isFiller ? nil : .record(channel, held, by: recordings.connection(of: channel.playlistID))
        }
        if let programme, isKnown || held != nil {
            guard programme.end > now else { return nil }
            if let recording = recordings.recording(of: channel, from: programme.start, to: programme.end) {
                return recording.state == .recording ? .stop(channel, recording) : .cancel(channel, recording)
            }
            if isKnown { return .record(channel, programme, by: recordings.connection(of: channel.playlistID)) }
        }
        if let recording = recordings.recordingNow(on: channel) { return .stop(channel, recording) }
        return .recordFor(channel, by: recordings.connection(of: channel.playlistID))
    }

    var title: String {
        switch self {
        case .record, .recordFor: LiveRecordingText.record
        case .length(_, let minutes, _): LiveRecordingText.length(minutes)
        case .stop: LiveRecordingText.stop
        case .cancel: LiveRecordingText.cancel
        }
    }

    /// Which programme it's about. The recording's own where there is one.
    func subject(now: Date = Date()) -> String? {
        switch self {
        case .record(_, let programme, _): LiveRecordingText.subject(programme, now: now)
        case .recordFor, .length: nil
        case .stop(let channel, let recording), .cancel(let channel, let recording):
            if let title = recording.programme?.title {
                LiveRecordingText.subject(title, recording.shownStart, recording.shownEnd, now: now)
            } else {
                // By the clock, it can be over several programmes, and all of
                // it goes.
                (recording.start..<max(recording.start, recording.end)).formatted(.interval.hour().minute()) + " · " + channel.name
            }
        }
    }

    var symbol: String? {
        switch self {
        case .record, .recordFor: LiveRecordingText.symbol
        case .length: nil
        case .stop: LiveRecordingText.stopSymbol
        case .cancel: LiveRecordingText.cancelSymbol
        }
    }

    /// The lengths, where this is the row that leads to them.
    var lengths: [LiveRecordingOffer]? {
        guard case .recordFor(let channel, let connection) = self else { return nil }
        return LiveRecordingText.lengths.map { .length(channel, minutes: $0, by: connection) }
    }

    /// Does it, and says how that went in the short note.
    @MainActor
    func perform(_ recordings: LiveRecordings = .shared) {
        Task {
            let outcome: LiveRecordings.Outcome? = switch self {
            case .record(let channel, let programme, let connection): await recordings.record(programme, on: channel, by: connection)
            case .recordFor: nil
            case .length(let channel, let minutes, let connection): await recordings.record(minutes: minutes, of: channel, by: connection)
            case .stop(let channel, let recording): await recordings.stop(recording, in: channel.playlistID)
            case .cancel(let channel, let recording): await recordings.delete(recording, in: channel.playlistID)
            }
            if let outcome { LiveToast.show(LiveRecordingText.note(outcome), low: true) }
        }
    }
}
