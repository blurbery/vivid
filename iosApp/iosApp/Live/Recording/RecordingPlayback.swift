import Foundation

/// Plays a finished recording from the viewer's own server in the main player,
/// by the road a download takes: everything it needs is known before it
/// starts, and the media server is never told of it. Its address and its key
/// go to the server it's on and nowhere else.
@MainActor
enum RecordingPlayback {
    /// Which recording, as one piece of text where a download has its ID.
    struct Token: Hashable, Sendable {
        nonisolated static let prefix = "vivid-recording:"
        var playlistID: String
        var id: Int
        /// The connection it came by (`LiveRecording.connection`). It can play
        /// on, in Picture in Picture, after the playlist is connected to a
        /// server that calls something else by its number.
        var connection = 0

        var text: String { "\(Self.prefix)\(id):\(connection):\(playlistID)" }

        init(playlistID: String, id: Int, connection: Int = 0) { (self.playlistID, self.id, self.connection) = (playlistID, id, connection) }

        nonisolated init?(_ text: String?) {
            guard let text, text.hasPrefix(Self.prefix) else { return nil }
            let parts = text.dropFirst(Self.prefix.count).split(separator: ":", maxSplits: 2)
            guard parts.count == 3, let id = Int(parts[0]), let connection = Int(parts[1]) else { return nil }
            (playlistID, self.id, self.connection) = (String(parts[2]), id, connection)
        }
    }

    enum Failure: LocalizedError {
        case gone, disconnected

        var errorDescription: String? {
            switch self {
            case .gone: LiveRecordingText.failure(.gone)
            case .disconnected: LiveRecordingText.failure(.wrongLogin)
            }
        }
    }

    private static let session = "offline-"

    /// Opens it. It carries on where it was left on this device unless
    /// `fromStart`.
    static func play(_ recording: LiveRecording, in playlistID: String, fromStart: Bool, router: AppRouter) {
        guard recording.state.canBeWatched else { return }
        let token = Token(playlistID: playlistID, id: recording.id, connection: recording.connection)
        // A channel that's on would go on under it.
        LiveBroadcastPlayback.shared.stop()
        LivePlayback.shared.stop()
        router.presentOfflinePlayer(downloadId: token.text, contentId: token.text, startFromBeginning: fromStart)
    }

    /// What the player needs to start, with nothing asked of anybody.
    static func prepare(_ token: Token, startFromBeginning: Bool, override: Double?, keepsOverride: Bool, store: LivePlaylistStore = .shared,
                        recordings: LiveRecordings = .shared) throws -> OfflinePreparedPlayback {
        guard let recording = recordings.recording(token), recording.state.canBeWatched else { throw Failure.gone }
        guard let login = store.recordingLogin(of: token.playlistID), let url = DispatcharrClient.file(recording.id, on: login.server) else { throw Failure.disconnected }
        let place = LiveRecordingPlaces.place(of: recording, in: token.playlistID)
        let position = OfflinePlaybackBuilder.startPosition(
            saved: place.map { SavedProgress(position: $0.position, duration: $0.duration, completed: false, updatedAt: $0.at) }, manifestDuration: nil,
            startFromBeginning: startFromBeginning, override: override, keepsOverride: keepsOverride)
        let version = FileVersion(
            fileId: recording.id, fileName: nil, resolution: nil, codecVideo: nil, codecAudio: nil, hdr: nil, container: "mkv", fileSize: nil,
            // Nobody has said how long the file is, so the engine's own word is taken.
            duration: nil, bitrate: nil, videoTracks: nil, audioTracks: nil, subtitleTracks: nil, chapters: nil, intro: nil, credits: nil, recap: nil)
        let session = PlaybackSessionResponse(
            sessionId: session + token.text, userId: nil, profileId: nil, mediaFileId: recording.id, playMethod: "direct", position: position, isPaused: false,
            streamUrl: url.absoluteString, audioTrackIndex: nil, durationSeconds: nil, timelineOffsetSeconds: 0, subtitleUrls: nil, playbackInfo: nil)
        return OfflinePreparedPlayback(
            prepared: PreparedPlayback(watchDetail: WatchDetail(recording: recording, token: token, title: LiveRecordingText.title(recording, in: token.playlistID, store), version: version),
                                       selectedVersion: version, session: session),
            acceptedAudioTrackIndex: nil, downloadId: token.text, mediaItemId: token.text, seriesKey: nil, lastEpisodeNumber: nil, posterFileURL: nil)
    }

    /// The request the engine opens it with, or nil for anything that isn't a
    /// recording. Asked before any media server is, so neither is ever sent
    /// the other's sign-in.
    static func request(for session: PlaybackSessionResponse, store: LivePlaylistStore = .shared) -> StreamRequest?? {
        guard session.sessionId.hasPrefix(Self.session), let token = Token(String(session.sessionId.dropFirst(Self.session.count))) else { return nil }
        guard let login = store.recordingLogin(of: token.playlistID), let url = DispatcharrClient.file(token.id, on: login.server), url.absoluteString == session.streamUrl else {
            return .some(nil)
        }
        return .some(StreamRequest(url: url, headers: DispatcharrClient.header(login.key), serverUrl: login.server.absoluteString, staysOnServer: true))
    }

    /// Keeps how far it got, on this device. False for anything else.
    static func save(_ mediaItemID: String, position: Double, duration: Double, isFinished: Bool, recordings: LiveRecordings = .shared) -> Bool {
        guard let token = Token(mediaItemID) else { return false }
        if let recording = recordings.recording(token) {
            LiveRecordingPlaces.set(isFinished ? nil : .init(position: position, duration: duration), for: recording, in: token.playlistID)
        }
        return true
    }
}

/// How far each recording was watched, on this device and for this server and
/// profile only.
@MainActor
enum LiveRecordingPlaces {
    struct Place: Codable, Equatable {
        var position: Double
        /// 0 when it isn't known.
        var duration: Double
        var at = Date()

        /// What's left to watch. Nil when it isn't worth saying.
        var left: TimeInterval? { duration > 0 && position >= 30 && position < duration ? duration - position : nil }
    }

    /// The oldest go past this many.
    static let most = 200
    static var defaults = UserDefaults.standard
    static var scope: @MainActor () -> LiveScope? = { LiveScope.current }

    private static func key(_ scope: LiveScope) -> String { "vivid.liveRecordingPlaces.v1.\(scope.server).\(scope.profile)" }
    private static func read(_ key: String) -> [String: Place] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Place].self, from: $0) } ?? [:]
    }

    /// Every one, for a list to look its rows up in.
    static func all() -> [String: Place] { scope().map { read(key($0)) } ?? [:] }

    /// With when it began, as a server that's set up again counts from one.
    private static func name(_ recording: LiveRecording, _ playlistID: String) -> String {
        "\(playlistID)|\(recording.id)|\(Int(recording.start.timeIntervalSince1970))"
    }

    static func place(of recording: LiveRecording, in playlistID: String, from all: [String: Place]? = nil) -> Place? { (all ?? self.all())[name(recording, playlistID)] }

    static func set(_ place: Place?, for recording: LiveRecording, in playlistID: String) {
        guard let key = scope().map(key) else { return }
        var all = read(key)
        all[name(recording, playlistID)] = place
        if all.count > most { for old in all.sorted(by: { $0.value.at < $1.value.at }).prefix(all.count - most) { all[old.key] = nil } }
        if all.isEmpty { defaults.removeObject(forKey: key) } else if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: key) }
    }

    /// A playlist has gone, or is for another account, and its recordings'
    /// places with it, whoever's turn it is.
    static func forget(_ playlistID: String, _ scope: LiveScope) {
        let key = key(scope), all = read(key), kept = all.filter { !$0.key.hasPrefix(playlistID + "|") }
        guard kept.count != all.count else { return }
        if kept.isEmpty { defaults.removeObject(forKey: key) } else if let data = try? JSONEncoder().encode(kept) { defaults.set(data, forKey: key) }
    }

    /// A saved profile has gone.
    static func removeAll(_ scope: LiveScope) { defaults.removeObject(forKey: key(scope)) }
}

extension WatchDetail {
    /// A recording's, from what its server said of it.
    init(recording: LiveRecording, token: RecordingPlayback.Token, title: String, version: FileVersion) {
        contentId = token.text
        type = "movie"
        self.title = title
        year = nil
        overview = recording.programme?.overview
        versions = [version]
        subtitles = nil
        intro = nil
        credits = nil
        userData = nil
        seriesId = nil
        seriesTitle = nil
        seasonNumber = nil
        episodeNumber = nil
        effectiveSubtitleLanguage = nil
        effectiveSubtitleMode = nil
        effectiveShowForcedSubtitles = nil
        effectiveSubtitleTrackSignature = nil
    }
}
