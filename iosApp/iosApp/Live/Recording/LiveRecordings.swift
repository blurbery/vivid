import Foundation
import Observation

/// The recordings on the viewer's own servers: what there is, and asking for
/// more. The server makes and keeps every one, and this only tells it what to
/// do.
///
/// Nothing is asked for until a playlist has been connected, and nothing at
/// all while Live is closed.
@MainActor
@Observable
final class LiveRecordings {
    static let shared = LiveRecordings()

    /// What was done, or why it wasn't, for the short note.
    enum Outcome: Equatable, Sendable {
        case recording(String)
        case scheduled(String)
        case stopped(String)
        case cancelled(String)
        case deleted(String)
        case failed(LiveRecordingError)
    }

    /// Something that's being asked of a server, so a second press does
    /// nothing. The server makes two of whatever it's asked for twice.
    private enum Job: Hashable {
        case record(playlist: String, channel: Int, minute: Int)
        case change(playlist: String, id: Int)

        var playlist: String {
            switch self {
            case .record(let playlist, _, _), .change(let playlist, _): playlist
            }
        }
    }

    private var lists: [String: [LiveRecording]] = [:]
    private(set) var problems: [String: LiveRecordingError] = [:]
    private(set) var reading: Set<String> = []
    /// Goes up as what's marked in a guide may have changed.
    private(set) var revision = 0

    @ObservationIgnored private let store: @MainActor () -> LivePlaylistStore
    @ObservationIgnored private let client: DispatcharrClient
    @ObservationIgnored private let now: @MainActor @Sendable () -> Date
    @ObservationIgnored private let scope: @MainActor () -> LiveScope?
    @ObservationIgnored private var owner: LiveScope?
    @ObservationIgnored private var readAt: [String: Date] = [:]
    @ObservationIgnored private var jobs: Set<Job> = []
    /// Goes up as a playlist's list is dropped, so a reading that's still under
    /// way doesn't hold up the next.
    @ObservationIgnored private var connections: [String: Int] = [:]
    /// Goes up with each change, so a list asked for before it isn't taken
    /// after it.
    @ObservationIgnored private var changes: [String: Int] = [:]

    /// The least between two readings nobody asked for.
    static let spacing: TimeInterval = 50

    init(client: DispatcharrClient = .live, store: @escaping @MainActor () -> LivePlaylistStore = { .shared },
         scope: @escaping @MainActor () -> LiveScope? = { LiveScope.current }, now: @escaping @MainActor @Sendable () -> Date = { Date() }) {
        self.client = client
        self.store = store
        self.scope = scope
        self.now = now
    }

    // MARK: What there is

    /// The playlists that can show recordings, in the sidebar's order.
    var playlists: [LivePlaylist] {
        followScope()
        return store().playlists.filter { (store().recordingLink(of: $0.id)?.access ?? .none) != .none }
    }

    var isOffered: Bool { !playlists.isEmpty }

    /// Whether this playlist's channels can be recorded.
    func canRecord(_ playlistID: String) -> Bool {
        followScope()
        return store().recordingLink(of: playlistID).map { $0.access == .record && !$0.needsSignIn } ?? false
    }

    func recordings(of playlistID: String) -> [LiveRecording] {
        followScope()
        return lists[playlistID] ?? []
    }

    /// The one that's playing, as long as it's still this connection's.
    func recording(_ token: RecordingPlayback.Token) -> LiveRecording? {
        // It plays on after its playlist is removed or disconnected.
        guard store().recordingLink(of: token.playlistID) != nil else { return nil }
        return recordings(of: token.playlistID).first { $0.id == token.id && $0.connection == token.connection }
    }

    /// The recording of a programme that's under way or still to come. Each
    /// one is its own: of three set on a channel, this is the one for these
    /// times.
    func recording(of channel: LiveBroadcast, from start: Date, to end: Date) -> LiveRecording? {
        recordings(of: channel.playlistID).first { [.scheduled, .recording].contains($0.state) && $0.covers(channel: channel.streamID, start: start, end: end) }
    }

    /// What's recording on a channel now, whatever the guide calls it.
    func recordingNow(on channel: LiveBroadcast) -> LiveRecording? {
        recordings(of: channel.playlistID).first { $0.isRecording(channel: channel.streamID) }
    }

    // MARK: Reading

    /// Live is on screen: each list is read if it hasn't been for a while.
    func look() {
        for playlist in playlists where readAt[playlist.id].map({ now().timeIntervalSince($0) >= Self.spacing }) ?? true {
            Task { await read(playlist.id) }
        }
    }

    func read(_ playlistID: String) async {
        followScope()
        guard !reading.contains(playlistID), let login = login(playlistID) else { return }
        let owner = owner, change = changes[playlistID, default: 0], connection = connections[playlistID, default: 0]
        reading.insert(playlistID)
        readAt[playlistID] = now()
        defer { if owner == self.owner, connection == connections[playlistID, default: 0] { reading.remove(playlistID) } }
        do {
            let list = try await client.recordings(login, now: now())
            guard owner == scope(), login == self.login(playlistID) else { return }
            problems[playlistID] = nil
            store().recordingAnswered(playlistID)
            // Something was recorded or stopped while it was on its way, so
            // it's asked for again and not believed.
            guard change == changes[playlistID, default: 0] else {
                readAt[playlistID] = nil
                return
            }
            take(list, playlistID)
        } catch {
            guard owner == scope(), login == self.login(playlistID), let problem = error as? LiveRecordingError else { return }
            problems[playlistID] = problem
            if problem == .wrongLogin { store().recordingNeedsSignIn(playlistID) }
        }
    }

    private func take(_ list: [LiveRecording], _ playlistID: String) {
        let connection = connection(of: playlistID)
        let list = list.map { one in
            var one = one
            one.connection = connection
            return one
        }
        guard lists[playlistID] != list else { return }
        lists[playlistID] = list
        revision += 1
    }

    // MARK: Changing

    /// Records a programme, or from now for so many minutes where nothing says
    /// what's on.
    /// `connection` is the one its menu opened on: channels have other numbers
    /// on another server.
    func record(_ programme: LiveProgramme, on channel: LiveBroadcast, by connection: Int? = nil) async -> Outcome? {
        guard connection == nil || connection == self.connection(of: channel.playlistID) else { return .failed(.gone) }
        let told = LiveRecordedProgramme(title: programme.title.title, subtitle: programme.episode?.title, overview: programme.title.overview,
                                         start: programme.start, end: programme.end)
        return await record(LiveRecordingOrder(channel: channel.streamID, start: programme.start, end: programme.end, programme: told), on: channel, as: told.title)
    }

    func record(minutes: Int, of channel: LiveBroadcast, by connection: Int? = nil) async -> Outcome? {
        guard connection == nil || connection == self.connection(of: channel.playlistID) else { return .failed(.gone) }
        let start = now()
        return await record(LiveRecordingOrder(channel: channel.streamID, start: start, end: start.addingTimeInterval(TimeInterval(minutes) * 60)), on: channel,
                            as: channel.name)
    }

    private func record(_ order: LiveRecordingOrder, on channel: LiveBroadcast, as title: String) async -> Outcome? {
        let playlistID = channel.playlistID
        guard order.end > now() else { return .failed(.over) }
        guard recording(of: channel, from: order.start, to: order.end) == nil else { return nil }
        let isLater = order.start > now()
        // By the clock two presses begin at different moments, and are still one.
        let minute = order.programme == nil ? -1 : Int(order.start.timeIntervalSince1970 / 60)
        return await work(.record(playlist: playlistID, channel: order.channel, minute: minute), playlistID) { client, login, now, isStill in
            // Another device, or the server's own page, may have set it since
            // this list was read, and the server would make a second.
            let list = try await client.recordings(login, now: now)
            if list.contains(where: { [.scheduled, .recording].contains($0.state) && $0.covers(channel: order.channel, start: order.start, end: order.end) }) {
                return Answer(list: list, outcome: isLater ? .scheduled(title) : .recording(title))
            }
            try await isStill()
            let made = try await client.record(order, login, now: now)
            return Answer(list: list, outcome: isLater ? .scheduled(title) : .recording(title), made: made)
        }
    }

    /// Ends one that's recording. What there is of it is kept.
    func stop(_ recording: LiveRecording, in playlistID: String) async -> Outcome? {
        if let problem = problem(with: recording, in: playlistID) { return .failed(problem) }
        let title = LiveRecordingText.title(recording, in: playlistID, store())
        return await work(.change(playlist: playlistID, id: recording.id), playlistID) { client, login, now, _ in
            try await client.stop(recording.id, login)
            // It has stopped, whether or not the list can be read after it.
            return Answer(list: try? await client.recordings(login, now: now), outcome: .stopped(title), stopped: recording.id)
        }
    }

    /// Takes away the one recording that's given, and no other: one that's
    /// still to come, or one that's been made, with its file.
    func delete(_ recording: LiveRecording, in playlistID: String) async -> Outcome? {
        if let problem = problem(with: recording, in: playlistID) { return .failed(problem) }
        let title = LiveRecordingText.title(recording, in: playlistID, store()), isScheduled = recording.state == .scheduled
        let done = isScheduled ? Outcome.cancelled(title) : .deleted(title), clock = self.now
        return await work(.change(playlist: playlistID, id: recording.id), playlistID) { client, login, now, isStill in
            // The server takes the file away with either, so what was only
            // going to be cancelled is looked at first: a menu can have been
            // open since before it began.
            let list = try await client.recordings(login, now: now)
            guard let found = list.first(where: { $0.id == recording.id }) else { return Answer(list: list, outcome: done) }
            guard found.isSame(as: recording) else { return Answer(list: list, outcome: .failed(.gone)) }
            guard (found.state == .scheduled) == isScheduled, found.state != .recording else { return Answer(list: list, outcome: .failed(.begun)) }
            // By the time that answer came.
            if isScheduled, await clock() >= found.start { return Answer(outcome: .failed(.begun)) }
            try await isStill()
            try await client.delete(recording.id, login)
            return Answer(list: list, outcome: done, gone: recording.id)
        }
    }

    /// Why nothing may be done to it: this user only watches, or it's from
    /// before the playlist was connected to something else.
    private func problem(with recording: LiveRecording, in playlistID: String) -> LiveRecordingError? {
        guard let link = store().recordingLink(of: playlistID) else { return .gone }
        if link.needsSignIn { return .wrongLogin }
        if link.access != .record { return .notAllowed }
        guard recording.connection == connection(of: playlistID) else { return .gone }
        return recordings(of: playlistID).contains { $0.isSame(as: recording) } ? nil : .gone
    }

    /// What a server said to one thing that was asked of it: its whole list,
    /// where that was read, and what came, went or stopped.
    private struct Answer: Sendable {
        var list: [LiveRecording]?
        var outcome: Outcome
        var made: LiveRecording?
        var gone: Int?
        var stopped: Int?

        /// On a list that was read after it was done, which has what the
        /// server makes of it, or on the one that's here.
        func applied(to current: [LiveRecording], isAlone: Bool) -> [LiveRecording] {
            var list = isAlone ? list ?? current : current
            if !isAlone || self.list == nil, let place = list.firstIndex(where: { $0.id == stopped }) { list[place].state = .finishing }
            return list.filter { $0.id != made?.id && $0.id != gone } + (made.map { [$0] } ?? [])
        }
    }

    /// One thing at a time of each. Nil when it's being done already, or the
    /// viewer or the connection has changed meanwhile. `isStill` stops one of
    /// several steps once that has happened.
    private func work(_ job: Job, _ playlistID: String,
                      _ ask: @Sendable (DispatcharrClient, LiveRecordingLogin, Date, _ isStill: @MainActor @Sendable () throws -> Void) async throws -> Answer) async -> Outcome? {
        followScope()
        guard let login = login(playlistID) else { return .failed(.wrongLogin) }
        guard jobs.insert(job).inserted else { return nil }
        defer { jobs.remove(job) }
        let owner = owner
        let change = changes[playlistID, default: 0] + 1
        changes[playlistID] = change
        func isStill() -> Bool { owner == scope() && login == self.login(playlistID) }
        do {
            let answer = try await ask(client, login, now()) { [self] in
                guard owner == scope(), login == self.login(playlistID) else { throw CancellationError() }
            }
            guard isStill() else { return nil }
            // Two set one after the other can finish in either order, and the
            // list one of them read may not have the other in it.
            let isAlone = changes[playlistID] == change
            changes[playlistID, default: 0] += 1
            problems[playlistID] = nil
            take(answer.applied(to: recordings(of: playlistID), isAlone: isAlone), playlistID)
            if !isAlone || answer.list == nil { settle(playlistID, after: job) }
            return answer.outcome
        } catch {
            guard isStill(), let problem = error as? LiveRecordingError else { return nil }
            if problem == .wrongLogin { store().recordingNeedsSignIn(playlistID) }
            // It may have happened all the same, so the next look is soon.
            readAt[playlistID] = nil
            return .failed(problem)
        }
    }

    /// The last of several at once has the list read, so it's the server's own
    /// word again.
    private func settle(_ playlistID: String, after job: Job) {
        readAt[playlistID] = nil
        guard !jobs.contains(where: { $0 != job && $0.playlist == playlistID }) else { return }
        Task { await read(playlistID) }
    }

    // MARK: Whose they are

    private func login(_ playlistID: String) -> LiveRecordingLogin? { store().recordingLogin(of: playlistID) }

    /// The server and key a playlist has now, as a number that's good until
    /// Vivid closes. What the user may do there isn't part of it.
    func connection(of playlistID: String) -> Int { login(playlistID)?.hashValue ?? 0 }

    /// A playlist was disconnected, or connected as somebody else.
    func forget(_ playlistID: String) {
        changes[playlistID, default: 0] += 1
        connections[playlistID, default: 0] += 1
        reading.remove(playlistID)
        readAt[playlistID] = nil
        problems[playlistID] = nil
        if lists.removeValue(forKey: playlistID) != nil { revision += 1 }
    }

    /// Another server or profile has recordings of its own.
    private func followScope() {
        let scope = scope()
        guard scope != owner else { return }
        owner = scope
        guard !lists.isEmpty || !problems.isEmpty || !reading.isEmpty || !readAt.isEmpty else { return }
        lists = [:]
        problems = [:]
        reading = []
        readAt = [:]
        revision += 1
    }
}
