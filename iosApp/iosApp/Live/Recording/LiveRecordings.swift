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
    }

    private var lists: [String: [LiveRecording]] = [:]
    private(set) var problems: [String: LiveRecordingError] = [:]
    private(set) var reading: Set<String> = []
    /// Goes up as what's marked in a guide may have changed.
    private(set) var revision = 0

    @ObservationIgnored private let store: @MainActor () -> LivePlaylistStore
    @ObservationIgnored private let client: DispatcharrClient
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let scope: @MainActor () -> LiveScope?
    @ObservationIgnored private var owner: LiveScope?
    @ObservationIgnored private var readAt: [String: Date] = [:]
    @ObservationIgnored private var jobs: Set<Job> = []
    /// Goes up with each change, so a list asked for before it isn't taken
    /// after it.
    @ObservationIgnored private var changes: [String: Int] = [:]

    /// The least between two readings nobody asked for.
    static let spacing: TimeInterval = 50

    init(client: DispatcharrClient = .live, store: @escaping @MainActor () -> LivePlaylistStore = { .shared },
         scope: @escaping @MainActor () -> LiveScope? = { LiveScope.current }, now: @escaping @MainActor () -> Date = { Date() }) {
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
        let owner = owner, change = changes[playlistID, default: 0]
        reading.insert(playlistID)
        readAt[playlistID] = now()
        defer { if owner == self.owner { reading.remove(playlistID) } }
        do {
            let list = try await client.recordings(login, now: now())
            guard owner == scope(), login == self.login(playlistID) else { return }
            problems[playlistID] = nil
            // Something was recorded or stopped while it was on its way, so
            // it's asked for again and not believed.
            guard change == changes[playlistID, default: 0] else {
                readAt[playlistID] = nil
                return
            }
            take(list, playlistID)
        } catch {
            guard owner == scope(), let problem = error as? LiveRecordingError else { return }
            problems[playlistID] = problem
            if problem == .wrongLogin { store().recordingNeedsSignIn(playlistID) }
        }
    }

    private func take(_ list: [LiveRecording], _ playlistID: String) {
        guard lists[playlistID] != list else { return }
        lists[playlistID] = list
        revision += 1
    }

    // MARK: Changing

    /// Records a programme, or from now for so many minutes where nothing says
    /// what's on.
    func record(_ programme: LiveProgramme, on channel: LiveBroadcast) async -> Outcome? {
        let told = LiveRecordedProgramme(title: programme.title.title, subtitle: programme.episode?.title, overview: programme.title.overview,
                                         start: programme.start, end: programme.end)
        return await record(LiveRecordingOrder(channel: channel.streamID, start: programme.start, end: programme.end, programme: told), on: channel, as: told.title)
    }

    func record(minutes: Int, of channel: LiveBroadcast) async -> Outcome? {
        let start = now()
        return await record(LiveRecordingOrder(channel: channel.streamID, start: start, end: start.addingTimeInterval(TimeInterval(minutes) * 60)), on: channel,
                            as: channel.name)
    }

    private func record(_ order: LiveRecordingOrder, on channel: LiveBroadcast, as title: String) async -> Outcome? {
        let playlistID = channel.playlistID
        guard order.end > now() else { return .failed(.over) }
        guard recording(of: channel, from: order.start, to: order.end) == nil else { return nil }
        let isLater = order.start > now()
        return await work(.record(playlist: playlistID, channel: order.channel, minute: Int(order.start.timeIntervalSince1970 / 60)), playlistID) { client, login, now in
            // Another device, or the server's own page, may have set it since
            // this list was read, and the server would make a second.
            let list = try await client.recordings(login, now: now)
            if list.contains(where: { [.scheduled, .recording].contains($0.state) && $0.covers(channel: order.channel, start: order.start, end: order.end) }) {
                return Answer(list: list, outcome: isLater ? .scheduled(title) : .recording(title))
            }
            let made = try await client.record(order, login, now: now)
            return Answer(list: list, outcome: isLater ? .scheduled(title) : .recording(title), made: made)
        }
    }

    /// Ends one that's recording. What there is of it is kept.
    func stop(_ recording: LiveRecording, in playlistID: String) async -> Outcome? {
        let title = LiveRecordingText.title(recording, in: playlistID, store())
        return await work(.change(playlist: playlistID, id: recording.id), playlistID) { client, login, now in
            try await client.stop(recording.id, login)
            return Answer(list: try await client.recordings(login, now: now), outcome: .stopped(title))
        }
    }

    /// Takes away the one recording that's given, and no other: one that's
    /// still to come, or one that's been made, with its file.
    func delete(_ recording: LiveRecording, in playlistID: String) async -> Outcome? {
        let title = LiveRecordingText.title(recording, in: playlistID, store()), isScheduled = recording.state == .scheduled
        return await work(.change(playlist: playlistID, id: recording.id), playlistID) { client, login, _ in
            try await client.delete(recording.id, login)
            return Answer(outcome: isScheduled ? .cancelled(title) : .deleted(title), gone: recording.id)
        }
    }

    /// What a server said to one thing that was asked of it: its whole list,
    /// where that was read, and what came or went.
    private struct Answer: Sendable {
        var list: [LiveRecording]?
        var outcome: Outcome
        var made: LiveRecording?
        var gone: Int?

        func applied(to list: [LiveRecording]) -> [LiveRecording] { list.filter { $0.id != made?.id && $0.id != gone } + (made.map { [$0] } ?? []) }
    }

    /// One thing at a time of each. Nil when it's being done already, or the
    /// viewer has changed meanwhile.
    private func work(_ job: Job, _ playlistID: String,
                      _ ask: @Sendable (DispatcharrClient, LiveRecordingLogin, Date) async throws -> Answer) async -> Outcome? {
        followScope()
        guard let login = login(playlistID) else { return .failed(.wrongLogin) }
        guard jobs.insert(job).inserted else { return nil }
        defer { jobs.remove(job) }
        let owner = owner
        let change = changes[playlistID, default: 0] + 1
        changes[playlistID] = change
        do {
            let answer = try await ask(client, login, now())
            guard owner == scope() else { return nil }
            // Two set one after the other can finish in either order, and the
            // list one of them read may not have the other in it.
            let isAlone = changes[playlistID] == change
            changes[playlistID, default: 0] += 1
            problems[playlistID] = nil
            take(answer.applied(to: (isAlone ? answer.list : nil) ?? recordings(of: playlistID)), playlistID)
            if !isAlone { readAt[playlistID] = nil }
            return answer.outcome
        } catch {
            guard owner == scope(), let problem = error as? LiveRecordingError else { return nil }
            if problem == .wrongLogin { store().recordingNeedsSignIn(playlistID) }
            // It may have happened all the same, so the next look is soon.
            readAt[playlistID] = nil
            return .failed(problem)
        }
    }

    // MARK: Whose they are

    private func login(_ playlistID: String) -> LiveRecordingLogin? { store().recordingLogin(of: playlistID) }

    /// A playlist was disconnected, or connected as somebody else.
    func forget(_ playlistID: String) {
        changes[playlistID, default: 0] += 1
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
