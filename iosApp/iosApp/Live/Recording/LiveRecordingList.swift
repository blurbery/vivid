import Foundation

/// The Recordings list, the same on every device: what's recording now, what's
/// set to, soonest first, and what has been recorded, newest first.
struct LiveRecordingList: Equatable {
    struct Row: Identifiable, Equatable {
        struct ID: Hashable, Sendable {
            let playlistID: String
            let number: Int
        }

        let recording: LiveRecording
        let playlistID: String
        let title: String
        let channel: LiveBroadcast?
        let channelName: String
        /// The playlist's name, when more than one can record.
        var playlist: String?
        var place: LiveRecordingPlaces.Place?
        var canChange = true

        var id: ID { ID(playlistID: playlistID, number: recording.id) }

        var mark: LiveRecordingMark? {
            switch recording.state {
            case .recording: .recording
            case .scheduled: .scheduled
            default: nil
            }
        }

        /// What can be done to it, over and above watching it. Nil for a user
        /// who may only watch.
        var action: Action? {
            guard canChange else { return nil }
            return switch recording.state {
            case .recording: .stop
            case .scheduled: .cancel
            default: .delete
            }
        }
    }

    enum Action: Hashable, Sendable {
        case stop, cancel, delete

        var title: String {
            switch self {
            case .stop: LiveRecordingText.stop
            case .cancel: LiveRecordingText.cancel
            case .delete: LiveRecordingText.delete
            }
        }

        var symbol: String {
            switch self {
            case .stop: LiveRecordingText.stopSymbol
            case .cancel: LiveRecordingText.cancelSymbol
            case .delete: "trash"
            }
        }
    }

    enum Kind: Hashable, Sendable {
        case now, scheduled, recorded

        var title: String {
            switch self {
            case .now: String(localized: "Recording Now", comment: "Live > Recordings: a heading over what the viewer's server is recording")
            case .scheduled: String(localized: "Scheduled", comment: "Live > Recordings: a heading over what the viewer's server is going to record")
            case .recorded: String(localized: "live.recordings.recorded", defaultValue: "Recorded", comment: "Live > Recordings: a heading over finished recordings")
            }
        }
    }

    struct Section: Identifiable, Equatable {
        let id: Kind
        let rows: [Row]
    }

    var sections: [Section]
    /// Whether any of them can be added to.
    var canRecord = true
    var rows: [Row] { sections.flatMap(\.rows) }

    @MainActor
    init(store: LivePlaylistStore = .shared, recordings: LiveRecordings = .shared) {
        let playlists = recordings.playlists
        let places = LiveRecordingPlaces.all()
        canRecord = playlists.contains { recordings.canRecord($0.id) }
        let all = playlists.flatMap { playlist in
            let canChange = recordings.canRecord(playlist.id)
            return recordings.recordings(of: playlist.id).map { recording in
                let channel = store.broadcast("\(LiveBroadcast.prefix)\(playlist.id).\(recording.channel)")
                return Row(recording: recording, playlistID: playlist.id, title: LiveRecordingText.title(recording, in: playlist.id, store), channel: channel,
                           channelName: channel.map { store.noteName(ofChannel: $0.id, or: $0.name) } ?? "", playlist: playlists.count > 1 ? playlist.name : nil,
                           place: recording.state.canBeWatched ? LiveRecordingPlaces.place(of: recording, in: playlist.id, from: places) : nil, canChange: canChange)
            }
        }
        sections = Self.sections(all)
    }

    static func sections(_ all: [Row]) -> [Section] {
        func pick(_ kind: Kind, _ isIn: (LiveRecording.State) -> Bool, soonestFirst: Bool = false) -> Section? {
            let rows = all.filter { isIn($0.recording.state) }.sorted { one, other in
                let (a, b) = (one.recording.start, other.recording.start)
                return a == b ? one.recording.id < other.recording.id : soonestFirst ? a < b : a > b
            }
            return rows.isEmpty ? nil : Section(id: kind, rows: rows)
        }
        return [pick(.now, { $0 == .recording || $0 == .finishing }), pick(.scheduled, { $0 == .scheduled }, soonestFirst: true),
                pick(.recorded, { $0.canBeWatched || $0 == .failed })].compactMap { $0 }
    }

    // MARK: Words

    /// "Yesterday, 8:30 pm".
    @MainActor
    static func when(_ row: Row) -> String { LiveSettingsCopy.when(row.recording.shownStart) }

    /// At the row's far end: until when, how long, what's left, or what went
    /// wrong.
    static func tail(_ row: Row) -> String {
        let recording = row.recording, length = LiveGuideText.length(seconds: recording.shownEnd.timeIntervalSince(recording.shownStart))
        switch recording.state {
        case .recording: return String(localized: "Until \(recording.shownEnd.formatted(date: .omitted, time: .shortened))", comment: "Live: when what's on ends, such as Until 8:15 pm")
        case .finishing: return String(localized: "Finishing…", comment: "Live > Recordings: the server is still making the file")
        case .scheduled: return length
        case .failed: return String(localized: "Couldn’t record", comment: "Live > Recordings: nothing came of this one")
        case .recorded, .stoppedEarly:
            if let left = row.place?.left { return String(localized: "\(LiveGuideText.length(seconds: left)) left", comment: "Live > Recordings: how much is still to be watched, such as 19m left") }
            return recording.state == .stoppedEarly ? String(localized: "Stopped early", comment: "Live > Recordings: it was stopped or cut short, and can be watched") : length
        }
    }

    static var emptyTitle: String { String(localized: "No recordings yet", comment: "Live > Recordings: nothing has been recorded") }
    static var emptyHelp: String { String(localized: "Press and hold a programme to record it on your server.", comment: "Live > Recordings: under No recordings yet") }

    static func deleteQuestion(_ title: String) -> String { String(localized: "Delete “\(title)”?", comment: "Live > Recordings: asked before a recording is deleted") }
    static var deleteWarning: String {
        String(localized: "This deletes the recording from your server, for everyone who uses it.", comment: "Live > Recordings: under the question asked before one is deleted")
    }
}

extension LiveRecordingList {
    /// A press on a row: a finished one plays, one that's recording plays its
    /// channel, and nothing else does anything.
    enum Press: Equatable {
        case play
        case channel(LiveBroadcast)
        /// The row's own menu.
        case menu
    }

    static func press(_ row: Row) -> Press {
        switch row.recording.state {
        case .recorded, .stoppedEarly: .play
        case .recording: row.channel.map(Press.channel) ?? .menu
        case .scheduled, .finishing, .failed: .menu
        }
    }

    @MainActor
    static func perform(_ row: Row, recordings: LiveRecordings = .shared) {
        Task {
            let outcome: LiveRecordings.Outcome? = switch row.action {
            case nil: nil
            case .stop: await recordings.stop(row.recording, in: row.playlistID)
            case .cancel, .delete: await recordings.delete(row.recording, in: row.playlistID)
            }
            if let outcome { LiveToast.show(LiveRecordingText.note(outcome), low: true) }
        }
    }
}
