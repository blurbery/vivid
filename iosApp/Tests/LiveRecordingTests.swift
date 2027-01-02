import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Recording on a Dispatcharr server of the viewer's own. Every reply here was
/// written by hand from what such a server is known to say.
final class LiveRecordingTests: XCTestCase {
    private static let server = URL(string: "http://tv.example:9191")!
    private static let login = LiveRecordingLogin(server: server, key: "harbour-key")
    /// 2027-01-02 09:00:00 UTC.
    private static let now = Date(timeIntervalSince1970: 1_798_880_400)

    /// Answers by method and path, and remembers what it was asked.
    private final class Server: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [URLRequest] = []
        private let answers: [String: (Int, String)]
        init(_ answers: [String: (Int, String)]) { self.answers = answers }
        var requests: [URLRequest] { lock.withLock { asked } }
        var lines: [String] { requests.map { ($0.httpMethod ?? "") + " " + ($0.url?.path(percentEncoded: true) ?? "") } }
        var client: DispatcharrClient {
            DispatcharrClient(send: { [self] request in
                lock.withLock { asked.append(request) }
                let (status, body) = answers[(request.httpMethod ?? "") + " " + (request.url?.path(percentEncoded: true) ?? "")] ?? (404, #"{"detail":"Not found."}"#)
                return (Data(body.utf8), status)
            })
        }
    }

    private func failure(_ work: () async throws -> Void) async -> LiveRecordingError? {
        do { try await work() } catch {
            if let error = error as? LiveRecordingError { return error }
            XCTFail("Another error: \(error)")
        }
        return nil
    }

    /// Asking for a new key takes the old one away from whatever else uses it.
    func testOnlyAUserWithNoneIsGivenAKey() async throws {
        for (body, isNone) in [(#"{"key":null}"#, true), (#"{"key":""}"#, true), (#"{"key":{"id":1}}"#, false), (#"{"key":["a"]}"#, false), (#"{"key":false}"#, false), ("{}", false)] {
            let server = Server(["POST /api/accounts/token/": (200, #"{"access":"t"}"#), "GET /api/accounts/api-keys/": (200, body),
                                 "POST /api/accounts/api-keys/generate/": (201, #"{"key":"new"}"#)])
            let key = try? await server.client.key(Self.server, username: "harbour", password: "tide")
            XCTAssertEqual(key, isNone ? "new" : nil, body)
            XCTAssertEqual(server.lines.contains("POST /api/accounts/api-keys/generate/"), isNone, body)
        }
    }

    // MARK: What's sent

    func testTheKeyIsOnlyEverInAHeader() throws {
        let order = LiveRecordingOrder(channel: 7, start: Self.now, end: Self.now + 3600, programme: nil)
        for ask in [DispatcharrClient.Ask.user, .recordings, .record(order), .stop(3), .delete(3)] {
            let request = try XCTUnwrap(DispatcharrClient.request(ask, of: URL(string: "http://tv.example:9191/guide")!, as: .key("harbour-key")))
            let address = try XCTUnwrap(request.url?.absoluteString)
            XCTAssertTrue(address.hasPrefix("http://tv.example:9191/api/") && address.hasSuffix("/"), address)
            XCTAssertFalse(address.contains("harbour-key"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-API-Key"), "harbour-key")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        let file = try XCTUnwrap(DispatcharrClient.file(42, on: Self.server))
        XCTAssertEqual(file.absoluteString, "http://tv.example:9191/api/channels/recordings/42/file/")
    }

    /// The key would go along with a redirect.
    func testARedirectStaysOnTheServer() throws {
        let old = try XCTUnwrap(URL(string: "https://tv.example/api/channels/recordings/"))
        XCTAssertTrue(DispatcharrClient.mayRedirect(from: old, to: old))
        for other in ["http://tv.example/api/channels/recordings/", "https://other.example/api/channels/recordings/",
                      "https://tv.example:9191/api/channels/recordings/", "https://tv.example/login/"] {
            XCTAssertFalse(DispatcharrClient.mayRedirect(from: old, to: try XCTUnwrap(URL(string: other))), other)
        }
    }

    func testAProgrammeIsAskedForInUTC() throws {
        let programme = LiveRecordedProgramme(title: "Night Ferry", subtitle: nil, overview: "The last crossing.", start: Self.now, end: Self.now + 5400)
        let order = LiveRecordingOrder(channel: 7, start: programme.start, end: programme.end, programme: programme)
        let body = try XCTUnwrap(DispatcharrClient.request(.record(order), of: Self.server, as: .key("k"))?.httpBody)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(sent["channel"] as? Int, 7)
        XCTAssertEqual(sent["start_time"] as? String, "2027-01-02T09:00:00Z")
        XCTAssertEqual(sent["end_time"] as? String, "2027-01-02T10:30:00Z")
        let told = try XCTUnwrap((sent["custom_properties"] as? [String: Any])?["program"] as? [String: Any])
        XCTAssertEqual(told["title"] as? String, "Night Ferry")
        XCTAssertEqual(told["end_time"] as? String, "2027-01-02T10:30:00Z")
    }

    // MARK: Signing in

    /// Another app may be using the key there is.
    func testAKeyThatIsThereIsNeverReplaced() async throws {
        let server = Server(["POST /api/accounts/token/": (200, #"{"access":"half-an-hour","refresh":"a-day"}"#), "GET /api/accounts/api-keys/": (200, #"{"key":"theirs"}"#)])
        let key = try await server.client.key(Self.server, username: "harbour", password: "tide")
        XCTAssertEqual(key, "theirs")
        XCTAssertEqual(server.lines, ["POST /api/accounts/token/", "GET /api/accounts/api-keys/"])
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer half-an-hour")
        XCTAssertFalse(server.requests.contains { $0.url?.absoluteString.contains("tide") == true })
    }

    func testOneWithoutAKeyIsGivenOne() async throws {
        let server = Server(["POST /api/accounts/token/": (200, #"{"access":"t"}"#), "GET /api/accounts/api-keys/": (200, #"{"key":null}"#),
                             "POST /api/accounts/api-keys/generate/": (201, #"{"key":"new"}"#)])
        let key = try await server.client.key(Self.server, username: "harbour", password: "tide")
        XCTAssertEqual(key, "new")
    }

    func testWhatAUserMayDo() throws {
        func user(_ level: Int, _ word: String?) throws -> DispatcharrUser {
            let custom = word.map { #"{"dvr_access":"\#($0)"}"# } ?? "{}"
            return try DispatcharrReply.user(Data(#"{"id":2,"username":"harbour","user_level":\#(level),"api_key":"secret","xc_password":"secret","custom_properties":\#(custom)}"#.utf8))
        }
        XCTAssertEqual(try user(10, "none").access, .record)
        XCTAssertTrue(try user(10, nil).isAdmin)
        XCTAssertEqual(try user(1, "manage").access, .record)
        XCTAssertFalse(try user(1, "manage").isAdmin)
        XCTAssertEqual(try user(1, "view").access, .watch)
        XCTAssertEqual(try user(1, nil).access, .watch)
        XCTAssertEqual(try user(1, "none").access, .none)
        XCTAssertEqual(try user(1, "request").access, .record, "one to come is tried")
        XCTAssertEqual(try user(0, "manage").access, .none)
        XCTAssertFalse(String(describing: try user(1, "view")).contains("secret"))
    }

    func testWhatGoesWrong() async throws {
        let page = "<!doctype html><title>Sign in</title>"
        for (status, body, expected) in [(401, "{}", LiveRecordingError.wrongLogin), (403, "{}", .blockedNetwork), (429, "{}", .tooMany),
                                         (200, page, .notDispatcharr), (302, "", .notDispatcharr), (404, page, .notDispatcharr), (502, page, .fault)] {
            let server = Server(["GET /api/accounts/users/me/": (status, body)])
            let problem = await failure { _ = try await server.client.user(Self.login) }
            XCTAssertEqual(problem, expected, "\(status)")
        }
        // Who they are was fine, so it's what they may do.
        let server = Server(["GET /api/channels/recordings/": (403, #"{"detail":"No."}"#)])
        let refused = await failure { _ = try await server.client.recordings(Self.login, now: Self.now) }
        XCTAssertEqual(refused, .notAllowed)
        for (version, expected) in [("0.29.1", LiveRecordingError.tooOld("0.29.1")), ("0.30.0", nil), ("0.35.1", nil), ("1.0", nil), ("dev", nil)] {
            let server = Server(["GET /api/core/version/": (200, #"{"version":"\#(version)","timestamp":null}"#)])
            let problem = await failure { _ = try await server.client.version(Self.server) }
            XCTAssertEqual(problem, expected, version)
        }
        let down = DispatcharrClient(send: { _ in throw URLError(.cannotConnectToHost) })
        let away = await failure { _ = try await down.user(Self.login) }
        XCTAssertEqual(away, .unreachable)
    }

    func testRecordingWhatHasGoneOrIsOver() async {
        let order = LiveRecordingOrder(channel: 7, start: Self.now, end: Self.now + 60, programme: nil)
        for (body, expected) in [(#"{"channel":["Invalid pk \"7\" - object does not exist."]}"#, LiveRecordingError.gone),
                                 (#"{"non_field_errors":["End time must be in the future."]}"#, .over)] {
            let server = Server(["POST /api/channels/recordings/": (400, body)])
            let problem = await failure { _ = try await server.client.record(order, Self.login, now: Self.now) }
            XCTAssertEqual(problem, expected)
        }
    }

    func testStoppingOneThatEndedAndDeletingOneThatHasGone() async throws {
        let server = Server(["POST /api/channels/recordings/3/stop/": (409, #"{"error":"Not recording"}"#)])
        try await server.client.stop(3, Self.login)
        try await server.client.delete(3, Self.login)
        XCTAssertEqual(server.lines, ["POST /api/channels/recordings/3/stop/", "DELETE /api/channels/recordings/3/"])
    }

    // MARK: Recordings

    private func one(_ id: Int, _ custom: String, start: String = "2027-01-02T08:28:00Z", end: String = "2027-01-02T10:05:00Z") -> String {
        #"{"id":\#(id),"channel":7,"start_time":"\#(start)","end_time":"\#(end)","task_id":"dvr-recording-\#(id)","custom_properties":\#(custom)}"#
    }

    private func read(_ items: [String]) throws -> [LiveRecording] { try DispatcharrReply.recordings(Data(("[" + items.joined(separator: ",") + "]").utf8), now: Self.now) }

    func testHowFarEachHasGot() throws {
        let over = "2027-01-02T08:50:00Z"
        let all = try read([
            one(1, #"{"status":"recording"}"#), one(2, "{}", start: "2027-01-02T12:00:00+00:00", end: "2027-01-02T13:00:00.123456+00:00"),
            one(3, #"{"status":"recording"}"#, end: over), one(4, #"{"status":"completed","remux_success":true}"#, end: over),
            one(5, #"{"status":"completed"}"#, end: over), one(6, #"{"status":"stopped","remux_success":true}"#),
            one(7, #"{"status":"interrupted","interrupted_reason":"no_stream_data"}"#), one(8, #"{"status":"interrupted","remux_success":true}"#),
            one(9, "{}", end: over), one(10, "null", start: "2027-01-03T12:00:00Z", end: "2027-01-03T13:00:00Z"),
        ])
        XCTAssertEqual(all.map(\.state), [.recording, .scheduled, .finishing, .recorded, .finishing, .stoppedEarly, .failed, .stoppedEarly, .failed, .scheduled])
        XCTAssertEqual(all[1].end.timeIntervalSince1970, 1_798_894_800, accuracy: 1)
    }

    func testOneThatCantBeReadDoesntCostTheRest() throws {
        XCTAssertEqual(try read([one(1, "{}"), #"{"id":2}"#, "null", "7", one(3, "{}", start: "yesterday"), one(4, "{}")]).map(\.id), [1, 4])
        XCTAssertThrowsError(try DispatcharrReply.recordings(Data("<html>".utf8), now: Self.now))
    }

    /// The server starts a little early and ends a little late, which marks
    /// neither neighbour.
    func testOnlyItsOwnProgrammeIsMarked() throws {
        let custom = #"{"program":{"title":"Night Ferry","start_time":"2027-01-02T08:30:00Z","end_time":"2027-01-02T10:00:00Z"}}"#
        let recording = try XCTUnwrap(read([one(1, custom)]).first), start = Self.now - 1800, end = Self.now + 3600
        XCTAssertEqual(recording.programme?.title, "Night Ferry")
        XCTAssertEqual(recording.shownStart, start)
        XCTAssertTrue(recording.covers(channel: 7, start: start, end: end))
        XCTAssertTrue(recording.covers(channel: 7, start: start + 20, end: end - 20), "a guide can shift a little")
        XCTAssertFalse(recording.covers(channel: 8, start: start, end: end))
        XCTAssertFalse(recording.covers(channel: 7, start: end, end: end + 3600))
        XCTAssertFalse(recording.covers(channel: 7, start: start - 3600, end: start))
        // By the clock, it's whatever it has most of.
        let clock = try XCTUnwrap(read([one(2, "{}")]).first)
        XCTAssertTrue(clock.covers(channel: 7, start: start, end: end))
        XCTAssertFalse(clock.covers(channel: 7, start: end, end: end + 3600))
    }

    func testADispatcharrPlaylistIsKnownByItsSignIn() throws {
        func account(_ message: String) throws -> XtreamAccount {
            try XtreamReply.account(Data(#"{"user_info":{"auth":1,"status":"Active","message":\#(message)},"server_info":{}}"#.utf8))
        }
        XCTAssertTrue(try account(#""Dispatcharr XC API""#).isDispatcharr)
        XCTAssertFalse(try account(#""Welcome""#).isDispatcharr)
        XCTAssertFalse(try account("null").isDispatcharr)
    }
}

/// What the viewer's recordings are, and changing them, against a server that
/// keeps a list as a real one does.
@MainActor
final class LiveRecordingsTests: XCTestCase {
    /// A made-up server. It makes two of whatever it's asked for twice, as the
    /// real one does.
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [(id: Int, body: [String: Any], status: String?)] = []
        private var next = 1
        private var asked: [String] = []
        private var _status: Int?
        private var _slow = false
        var status: Int? { get { lock.withLock { _status } } set { lock.withLock { _status = newValue } } }
        var isSlow: Bool { get { lock.withLock { _slow } } set { lock.withLock { _slow = newValue } } }
        private var _held = false, _waiting = 0
        /// Answers are made and not given until it's let go.
        var isHeld: Bool { get { lock.withLock { _held } } set { lock.withLock { _held = newValue } } }
        var waiting: Int { lock.withLock { _waiting } }
        private var _access = "manage"
        var access: String { get { lock.withLock { _access } } set { lock.withLock { _access = newValue } } }
        func set(_ id: Int, _ status: String) { lock.withLock { for place in kept.indices where kept[place].id == id { kept[place].status = status } } }
        var lines: [String] { lock.withLock { asked } }
        var ids: [Int] { lock.withLock { kept.map(\.id) } }
        func clear() { lock.withLock { asked = [] } }

        var client: DispatcharrClient {
            DispatcharrClient(send: { [self] request in
                if isSlow { try await Task.sleep(for: .milliseconds(40)) }
                let reply = lock.withLock { answer(request) }
                guard isHeld else { return reply }
                lock.withLock { _waiting += 1 }
                while isHeld { try await Task.sleep(for: .milliseconds(2)) }
                lock.withLock { _waiting -= 1 }
                return reply
            })
        }

        private func answer(_ request: URLRequest) -> (Data, Int) {
            let method = request.httpMethod ?? "", path = request.url?.path(percentEncoded: true) ?? ""
            asked.append(method + " " + path)
            if let _status { return (Data("{}".utf8), _status) }
            let number = path.split(separator: "/").compactMap { Int($0) }.last
            switch (method, path) {
            case ("GET", "/api/core/version/"): return (Data(#"{"version":"0.35.1"}"#.utf8), 200)
            case ("POST", "/api/accounts/token/"): return (Data(#"{"access":"t"}"#.utf8), 200)
            case ("GET", "/api/accounts/api-keys/"): return (Data(#"{"key":"harbour-key"}"#.utf8), 200)
            case ("GET", "/api/accounts/users/me/"): return (Data(#"{"username":"harbour","user_level":1,"custom_properties":{"dvr_access":"\#(_access)"}}"#.utf8), 200)
            case ("GET", "/api/channels/recordings/"): return (try! JSONSerialization.data(withJSONObject: kept.map(Self.told)), 200)
            case ("POST", "/api/channels/recordings/"):
                let body = try! JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: Any]
                kept.append((next, body, nil))
                next += 1
                return (try! JSONSerialization.data(withJSONObject: Self.told(kept[kept.count - 1])), 201)
            case ("DELETE", _): kept.removeAll { $0.id == number }; return (Data(), 204)
            case ("POST", _):
                for place in kept.indices where kept[place].id == number { kept[place].status = "stopped" }
                return (Data(#"{"success":true}"#.utf8), 200)
            default: return (Data("{}".utf8), 404)
            }
        }

        private static func told(_ one: (id: Int, body: [String: Any], status: String?)) -> [String: Any] {
            var body = one.body, custom = body["custom_properties"] as? [String: Any] ?? [:]
            body["id"] = one.id
            if let status = one.status { custom["status"] = status; custom["remux_success"] = status != "recording" }
            body["custom_properties"] = custom
            return body
        }
    }

    private let recorder = Recorder()
    private var saved: [LiveScope: Data] = [:]
    private var keychain: [String: String] = [:]
    private var scope: LiveScope? = LiveScope(server: "server", profile: "one")
    private var now = Date(timeIntervalSince1970: 1_798_880_400)
    private let service = StandInXtream()
    private var store: LivePlaylistStore!
    private var recordings: LiveRecordings!

    override func setUp() async throws {
        service.account = #"{"user_info":{"auth":1,"status":"Active","message":"Dispatcharr XC API"},"server_info":{}}"#
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { [weak self] in self?.scope }, now: { [weak self] in self?.now ?? Date() }, client: service.client, disk: LivePlaylistDiskCache(folder: nil),
            load: { [weak self] in self?.saved[$0] }, save: { [weak self] in self?.saved[$1] = $0 }, password: { [weak self] in self?.keychain[$0] },
            savePassword: { [weak self] password, id in
                self?.keychain[id] = password
                return self != nil
            }, removePassword: { [weak self] in self?.keychain[$0] = nil }))
        recordings = LiveRecordings(client: recorder.client, store: { [weak self] in self!.store }, scope: { [weak self] in self?.scope }, now: { [weak self] in self?.now ?? Date() })
    }

    private func wait(_ what: String, for condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "still waiting for " + what, line: line)
    }

    private func connected() async throws -> LiveBroadcast {
        let playlist = try await store.add(.init(address: "http://tv.example:9191", username: "harbour", password: "tide-4417"))
        XCTAssertTrue(store.offersRecording(playlist.id))
        XCTAssertFalse(recordings.canRecord(playlist.id))
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "harbour", access: .record), key: "harbour-key", to: playlist.id)
        return try XCTUnwrap(store.broadcast("broadcast.\(playlist.id).1"))
    }

    private func programme(_ title: String, _ hours: Double, on channel: LiveBroadcast) -> LiveProgramme {
        LiveProgramme(channelID: channel.id, start: now + hours * 3600, end: now + (hours + 1) * 3600, title: LiveTitle(id: title, kind: .series, title: title), episode: nil)
    }

    /// Three set on one channel: cancelling the one that's held leaves the
    /// other two, here and on the server.
    func testCancellingOneLeavesTheRest() async throws {
        let channel = try await connected(), three = [("The Long Paddock", 1.0), ("The Last Signal Box", 2), ("Rivers of the North", 3)].map { programme($0.0, $0.1, on: channel) }
        for one in three {
            let outcome = await recordings.record(one, on: channel)
            XCTAssertEqual(outcome, .scheduled(one.title.title))
        }
        XCTAssertEqual(recorder.ids, [1, 2, 3])
        XCTAssertEqual(LiveRecordingOffer.offer(for: channel.id, three[1], store: store, recordings: recordings, now: now)?.title, LiveRecordingText.cancel)
        let middle = try XCTUnwrap(recordings.recording(of: channel, from: three[1].start, to: three[1].end))
        let outcome = await recordings.delete(middle, in: channel.playlistID)
        XCTAssertEqual(outcome, .cancelled("The Last Signal Box"))
        XCTAssertEqual(recorder.ids, [1, 3])
        XCTAssertEqual(recordings.recordings(of: channel.playlistID).compactMap(\.programme?.title), ["The Long Paddock", "Rivers of the North"])
        XCTAssertEqual(three.map { recordings.recording(of: channel, from: $0.start, to: $0.end) != nil }, [true, false, true])
        XCTAssertEqual(LiveRecordingOffer.offer(for: channel.id, three[1], store: store, recordings: recordings, now: now)?.title, LiveRecordingText.record)
    }

    /// Two quick presses, a press on another device, and one on this that
    /// hadn't heard of it: the server would make one for each.
    func testNothingIsRecordedTwice() async throws {
        let channel = try await connected(), show = programme("Night Ferry", 1, on: channel)
        recorder.isSlow = true
        let recordings = recordings!
        let first = Task { await recordings.record(show, on: channel) }, second = Task { await recordings.record(show, on: channel) }
        let outcomes = [await first.value, await second.value]
        XCTAssertEqual(outcomes.compactMap { $0 }, [.scheduled("Night Ferry")])
        XCTAssertEqual(recorder.ids, [1])
        let other = LiveRecordings(client: recorder.client, store: { [weak self] in self!.store }, scope: { [weak self] in self?.scope }, now: { [weak self] in self?.now ?? Date() })
        let again = await other.record(show, on: channel)
        XCTAssertEqual(again, .scheduled("Night Ferry"))
        XCTAssertEqual(recorder.ids, [1])
    }

    /// Several set or cancelled at once, with each list read before the others
    /// were there.
    func testOnesDoneTogetherAreAllKept() async throws {
        let channel = try await connected(), three = (1...3).map { programme("Show \($0)", Double($0), on: channel) }
        recorder.isSlow = true
        let recordings = recordings!
        let made = three.map { show in Task { await recordings.record(show, on: channel) } }
        for task in made { _ = await task.value }
        func titles() -> [String] { recordings.recordings(of: channel.playlistID).compactMap(\.programme?.title).sorted() }
        XCTAssertEqual(titles(), ["Show 1", "Show 2", "Show 3"])
        let gone = recordings.recordings(of: channel.playlistID).filter { $0.programme?.title != "Show 2" }.map { one in Task { await recordings.delete(one, in: channel.playlistID) } }
        for task in gone { _ = await task.value }
        XCTAssertEqual(titles(), ["Show 2"])
        XCTAssertEqual(recorder.ids.count, 1)
    }

    func testWhatsOnNowIsRecordedAndStopped() async throws {
        let channel = try await connected(), show = programme("Low Tide", -0.5, on: channel)
        let begun = await recordings.record(show, on: channel)
        XCTAssertEqual(begun, .recording("Low Tide"))
        let recording = try XCTUnwrap(recordings.recordingNow(on: channel))
        guard case .stop = LiveRecordingOffer.offer(for: channel.id, show, store: store, recordings: recordings, now: now) else { return XCTFail("It can be stopped") }
        let ended = await recordings.stop(recording, in: channel.playlistID)
        XCTAssertEqual(ended, .stopped("Low Tide"))
        XCTAssertEqual(recordings.recordings(of: channel.playlistID).map(\.state), [.stoppedEarly])
        XCTAssertNil(recordings.recordingNow(on: channel))
        // And one that's over can't be recorded.
        let late = await recordings.record(programme("Gone", -3, on: channel), on: channel)
        XCTAssertEqual(late, .failed(.over))
    }

    func testNothingIsOfferedWithoutAConnection() async throws {
        let channel = try await connected(), show = programme("Night Ferry", 1, on: channel)
        store.disconnectRecording(channel.playlistID)
        XCTAssertNil(LiveRecordingOffer.offer(for: channel.id, show, store: store, recordings: recordings, now: now))
        XCTAssertFalse(recordings.isOffered)
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "harbour", access: .watch), key: "harbour-key", to: channel.playlistID)
        XCTAssertNil(LiveRecordingOffer.offer(for: channel.id, show, store: store, recordings: recordings, now: now), "may only watch")
        XCTAssertTrue(recordings.isOffered)
    }

    /// With no guide there's a length to choose, and nothing else to go by.
    func testAChannelWithNoGuideAsksHowLong() async throws {
        let channel = try await connected()
        let offer = try XCTUnwrap(LiveRecordingOffer.offer(for: channel.id, store: store, recordings: recordings, now: now))
        XCTAssertEqual(offer.lengths?.count, 4)
        let outcome = await recordings.record(minutes: 60, of: channel)
        XCTAssertEqual(outcome, .recording(channel.name))
        XCTAssertEqual(recordings.recordings(of: channel.playlistID).first?.end, now + 3600)
    }

    func testAKeyThatStopsWorkingSaysSo() async throws {
        let channel = try await connected()
        recorder.status = 401
        await recordings.read(channel.playlistID)
        XCTAssertEqual(store.recordingLink(of: channel.playlistID)?.needsSignIn, true)
        XCTAssertFalse(recordings.canRecord(channel.playlistID))
    }

    /// Another profile has recordings of its own, or none, and an answer for
    /// the one before is dropped.
    func testAnotherProfileSeesNoneOfThem() async throws {
        let channel = try await connected()
        _ = await recordings.record(programme("Night Ferry", 1, on: channel), on: channel)
        recorder.isHeld = true
        let late = Task { await recordings.read(channel.playlistID) }
        try await wait("the request") { recorder.waiting == 1 }
        scope = LiveScope(server: "server", profile: "two")
        XCTAssertEqual(recordings.recordings(of: channel.playlistID), [], "looked at before the answer comes, so it isn't this that clears it")
        recorder.isHeld = false
        await late.value
        XCTAssertEqual(recordings.recordings(of: channel.playlistID), [])
        XCTAssertFalse(recordings.isOffered)
    }

    /// Connected to something else while the last one's answer was on its way:
    /// nothing of it is taken, good or bad, and nothing more is asked.
    func testALateAnswerIsNotTheNewConnections() async throws {
        let channel = try await connected(), id = channel.playlistID
        func reconnect() throws {
            try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "other", access: .record), key: "other-key", to: id)
            recordings.forget(id)
        }
        recorder.isHeld = true
        let late = Task { await recordings.record(programme("Night Ferry", 1, on: channel), on: channel) }
        try await wait("the list") { recorder.waiting == 1 }
        try reconnect()
        recorder.isHeld = false
        let outcome = await late.value
        XCTAssertNil(outcome)
        XCTAssertEqual(recorder.ids, [], "the second step was never taken")
        XCTAssertEqual(recordings.recordings(of: id), [])

        recorder.status = 401
        recorder.isHeld = true
        let refused = Task { await recordings.read(id) }
        try await wait("the refusal") { recorder.waiting == 1 }
        store.disconnectRecording(id)
        try reconnect()
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "third", access: .record), key: "third-key", to: id)
        recorder.status = nil
        // The new one's own reading isn't held up by the old one's.
        let fresh = Task { await recordings.read(id) }
        try await wait("both") { recorder.waiting == 2 }
        recorder.isHeld = false
        await refused.value
        await fresh.value
        XCTAssertEqual(store.recordingLink(of: id)?.needsSignIn, false)
        XCTAssertNil(recordings.problems[id])
        // And one that was refused is well again once it answers.
        store.recordingNeedsSignIn(id)
        await recordings.read(id)
        XCTAssertEqual(store.recordingLink(of: id)?.needsSignIn, false)
    }

    /// A menu can have been open since before it began, and a cancel takes the
    /// file away.
    func testWhatHasBegunIsntCancelled() async throws {
        let channel = try await connected(), show = programme("Night Ferry", 1, on: channel)
        _ = await recordings.record(show, on: channel)
        let old = try XCTUnwrap(recordings.recordings(of: channel.playlistID).first)
        XCTAssertEqual(old.state, .scheduled)
        for status in ["recording", "completed"] {
            recorder.set(1, status)
            let outcome = await recordings.delete(old, in: channel.playlistID)
            XCTAssertEqual(outcome, .failed(.begun), status)
            XCTAssertEqual(recorder.ids, [1], status)
        }
        let now = try XCTUnwrap(recordings.recordings(of: channel.playlistID).first)
        XCTAssertEqual(now.state, .recorded, "and what it is now is shown")
        // One that begins while the list is being looked at, before the server
        // has said so.
        let soon = programme("Mudlarks", 0.01, on: channel)
        _ = await recordings.record(soon, on: channel)
        let waiting = try XCTUnwrap(recordings.recordings(of: channel.playlistID).first { $0.id == 2 })
        recorder.isHeld = true
        let cancel = Task { await recordings.delete(waiting, in: channel.playlistID) }
        try await wait("the list") { recorder.waiting == 1 }
        self.now += 60
        recorder.isHeld = false
        let late = await cancel.value
        XCTAssertEqual(late, .failed(.begun))
        XCTAssertEqual(recorder.ids, [1, 2])
        try await wait("the list to be read again") { recordings.reading.isEmpty }
        recorder.set(2, "completed")
        await recordings.read(channel.playlistID)
        _ = await recordings.delete(try XCTUnwrap(recordings.recordings(of: channel.playlistID).first { $0.id == 2 }), in: channel.playlistID)
        // Nor is anything from before the playlist was connected again, however
        // alike, as a question left on the screen can be.
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "other", access: .record), key: "other-key", to: channel.playlistID)
        recordings.forget(channel.playlistID)
        await recordings.read(channel.playlistID)
        let stale = await recordings.delete(now, in: channel.playlistID)
        XCTAssertEqual(stale, .failed(.gone))
        XCTAssertEqual(recorder.ids, [1])
        let fresh = try XCTUnwrap(recordings.recordings(of: channel.playlistID).first)
        // Another server's of the same number isn't it.
        let other = LiveRecording(id: now.id, channel: 2, start: now.start, end: now.end, programme: now.programme, state: now.state, connection: fresh.connection)
        let wrong = await recordings.delete(other, in: channel.playlistID)
        XCTAssertEqual(wrong, .failed(.gone))
        let done = await recordings.delete(fresh, in: channel.playlistID)
        XCTAssertEqual(done, .deleted("Night Ferry"))
        XCTAssertEqual(recorder.ids, [])
    }

    func testTwoStoppedTogetherBothShowIt() async throws {
        let channel = try await connected(), id = channel.playlistID, other = try XCTUnwrap(store.broadcast("broadcast.\(id).4"))
        for channel in [channel, other] { _ = await recordings.record(programme("Low Tide", -0.5, on: channel), on: channel) }
        recorder.set(1, "recording")
        recorder.set(2, "recording")
        await recordings.read(id)
        XCTAssertEqual(recordings.recordings(of: id).map(\.state), [.recording, .recording])
        recorder.isSlow = true
        let recordings = recordings!
        let stops = recordings.recordings(of: id).map { one in Task { await recordings.stop(one, in: id) } }
        for stop in stops { _ = await stop.value }
        XCTAssertFalse(recordings.recordings(of: id).contains { $0.state == .recording })
        try await wait("the server's own word") { recordings.recordings(of: id).map(\.state) == [.stoppedEarly, .stoppedEarly] }
    }

    func testAViewerWhoOnlyWatchesChangesNothing() async throws {
        let channel = try await connected(), id = channel.playlistID
        _ = await recordings.record(programme("Night Ferry", 1, on: channel), on: channel)
        recorder.set(1, "completed")
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "harbour", access: .watch), key: "harbour-key", to: id)
        await recordings.read(id)
        let list = LiveRecordingList(store: store, recordings: recordings), row = try XCTUnwrap(list.rows.first)
        XCTAssertNil(row.action)
        XCTAssertFalse(list.canRecord)
        XCTAssertEqual(LiveRecordingList.press(row), .play)
        let outcome = await recordings.delete(row.recording, in: id)
        XCTAssertEqual(outcome, .failed(.notAllowed))
        XCTAssertEqual(recorder.ids, [1])
    }

    /// Some guides call every programme by the channel's name.
    func testALaterProgrammeIsNeverTakenForWhatsOnNow() async throws {
        let channel = try await connected()
        _ = await recordings.record(programme("Low Tide", -0.5, on: channel), on: channel)
        let later = programme(channel.name, 2, on: channel)
        guard case .record(_, let programme, _)? = LiveRecordingOffer.offer(for: channel.id, later, store: store, recordings: recordings, now: now) else { return XCTFail("It's recorded for its own time") }
        XCTAssertEqual(programme.start, later.start)
    }

    /// Its menu was left open while the playlist was connected somewhere else,
    /// where a channel's number is another channel's.
    func testAMenuFromAnotherConnectionRecordsNothing() async throws {
        let channel = try await connected(), id = channel.playlistID, old = recordings.connection(of: id)
        try store.connectRecording(.init(server: URL(string: "http://other.example")!, user: "gull", access: .record), key: "other-key", to: id)
        recordings.forget(id)
        recorder.clear()
        let show = await recordings.record(programme("Night Ferry", 1, on: channel), on: channel, by: old), time = await recordings.record(minutes: 30, of: channel, by: old)
        XCTAssertEqual([show, time], [.failed(.gone), .failed(.gone)])
        XCTAssertEqual(recorder.lines, [])
    }

    // MARK: Connecting

    private func model(_ id: String) -> LiveRecordingModel {
        LiveRecordingModel(playlistID: id, store: store, client: recorder.client, recordings: recordings, scope: { [weak self] in self?.scope })
    }

    /// Another device can sign the playlist in to another server while the
    /// page is open, or while it's connecting.
    func testWhatWasTypedIsOnlyForTheServerItWasTypedFor() async throws {
        let id = try await store.add(.init(address: "http://tv.example:9191", username: "harbour", password: "tide-4417")).id
        let open = model(id), pending = model(id)
        open.password = "web-page-password"
        pending.password = "web-page-password"
        recorder.isHeld = true
        pending.connect()
        try await wait("the request") { recorder.waiting == 1 }
        try await store.signIn(id, .init(address: "http://other.example", username: "gull", password: "tide-4417"))
        recorder.clear()
        recorder.isHeld = false
        open.connect()
        try await wait("the pending one") { !pending.isConnecting }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(recorder.lines.filter { $0.contains("token") }.count, 0, "no password went anywhere after it")
        XCTAssertNil(store.recordingLink(of: id))
        for model in [open, pending] {
            XCTAssertEqual(model.password, "")
            XCTAssertEqual(model.username, "gull")
        }
    }

    /// An admin let the user record since it was connected.
    func testOpeningThePageLearnsWhatTheUserMayDo() async throws {
        let channel = try await connected(), id = channel.playlistID
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "harbour", access: .watch), key: "harbour-key", to: id)
        XCTAssertFalse(recordings.canRecord(id))
        let model = model(id)
        XCTAssertTrue(model.isPlain)
        await model.look()
        XCTAssertTrue(recordings.canRecord(id))
        // Or took it all away, until it's given back.
        recorder.access = "none"
        await model.look()
        XCTAssertEqual(store.recordingLink(of: id)?.access, LiveRecordingAccess.none)
        XCTAssertFalse(recordings.canRecord(id))
        XCTAssertFalse(recordings.isOffered)
        XCTAssertTrue(LiveSettingsCopy.recordingNotes(try XCTUnwrap(store.recordingLink(of: id))).contains(LiveSettingsCopy.noAccess))
        recorder.access = "manage"
        await model.look()
        XCTAssertTrue(recordings.canRecord(id))
        recorder.status = 401
        await model.look()
        XCTAssertTrue(recordings.canRecord(id), "only the list's own answer says the key is no good")
    }

    /// Two presses either side of a minute, where nothing says what's on.
    func testRecordingByTheClockTwiceIsOne() async throws {
        let channel = try await connected(), recordings = recordings!
        recorder.isHeld = true
        let first = Task { await recordings.record(minutes: 30, of: channel) }
        try await wait("the list") { recorder.waiting == 1 }
        now += 61
        let second = await recordings.record(minutes: 30, of: channel)
        XCTAssertNil(second)
        recorder.isHeld = false
        _ = await first.value
        XCTAssertEqual(recorder.ids, [1])
    }

    func testDisconnectingStopsAConnectionUnderWay() async throws {
        let channel = try await connected(), id = channel.playlistID, model = model(id)
        store.recordingNeedsSignIn(id)
        model.password = "web-page-password"
        recorder.isHeld = true
        model.connect()
        try await wait("the request") { recorder.waiting == 1 }
        model.disconnect()
        recorder.isHeld = false
        XCTAssertFalse(model.isConnecting)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertNil(store.recordingLink(of: id))
        XCTAssertNil(keychain[LivePlaylistEnvironment.recordingSecret(id)])
    }

    func testConnectingKeepsTheKeyAndNotThePassword() async throws {
        let playlist = try await store.add(.init(address: "http://tv.example:9191", username: "harbour", password: "tide-4417"))
        let model = LiveRecordingModel(playlistID: playlist.id, store: store, client: recorder.client, recordings: recordings, scope: { [weak self] in self?.scope })
        XCTAssertEqual(model.username, "harbour")
        XCTAssertFalse(model.canConnect)
        model.password = "web-page-password"
        model.connect()
        try await wait("the connection") { !model.isConnecting }
        XCTAssertNil(model.failure)
        XCTAssertEqual(store.recordingLink(of: playlist.id)?.access, .record)
        XCTAssertEqual(keychain[LivePlaylistEnvironment.recordingSecret(playlist.id)], "harbour-key")
        XCTAssertEqual(model.password, "")
        XCTAssertFalse(keychain.values.contains("web-page-password"))
        let text = saved.values.map { String(decoding: $0, as: UTF8.self) }.joined()
        XCTAssertFalse(text.contains("harbour-key") || text.contains("web-page-password"))

        // It goes with the playlist.
        store.remove(playlist.id)
        XCTAssertEqual(keychain, [:])
    }

    func testAWrongPasswordSaysWhichIsMeant() async throws {
        let playlist = try await store.add(.init(address: "http://tv.example:9191", username: "harbour", password: "tide-4417"))
        recorder.status = 401
        let model = LiveRecordingModel(playlistID: playlist.id, store: store, client: recorder.client, recordings: recordings, scope: { [weak self] in self?.scope })
        model.password = "tide-4417"
        model.connect()
        try await wait("the answer") { !model.isConnecting }
        XCTAssertEqual(model.failure, LiveSettingsCopy.recordingFailure(LiveRecordingError.wrongLogin, usesKey: false))
        XCTAssertNil(store.recordingLink(of: playlist.id))
        XCTAssertNil(keychain[LivePlaylistEnvironment.recordingSecret(playlist.id)])
    }
}

/// How a guide says what's recording.
@MainActor
final class LiveRecordingMarkTests: XCTestCase {
    private func programme(_ hours: Double) -> LiveProgramme {
        let start = Date(timeIntervalSince1970: 1_798_880_400 + hours * 3600)
        return LiveProgramme(channelID: "broadcast.p.1", start: start, end: start + 3600, title: LiveTitle(id: "t\(hours)", kind: .series, title: "Night Ferry"), episode: nil)
    }

    private func marks(_ text: NSAttributedString) -> Int {
        var count = 0
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in if value != nil { count += 1 } }
        return count
    }

    /// Red only while it's recording, and one that's set is as quiet as the
    /// words it's beside.
    func testOnlyARecordingIsRed() {
        XCTAssertEqual(LiveRecordingMark.recording.colour(beside: .gray), LiveEventText.tone)
        XCTAssertEqual(LiveRecordingMark.scheduled.colour(beside: .gray), .gray)
        XCTAssertEqual(marks(LiveRecordingMark.scheduled.inline(font: .systemFont(ofSize: 14), tone: .gray)), 1)
    }

    /// The row says which of its titles are set, so a mark goes by itself.
    func testARowKnowsEachOfItsOwn() {
        let (one, two) = (programme(1), programme(2))
        let row = LivePlaylistGuideRow(state: .listed, programmes: [one, two], recordings: [two.id: .scheduled])
        XCTAssertNil(row.recordings[one.id])
        XCTAssertEqual(row.recordings[two.id], .scheduled)
        XCTAssertNotEqual(row, LivePlaylistGuideRow(state: .listed, programmes: [one, two]))
    }

    /// A channel that can't record looks nothing up and draws nothing new.
    func testAnyOtherChannelHasNoMark() {
        XCTAssertNil(LiveRecordingMark.of(programme(1)))
        XCTAssertNil(LiveRecordingMark.now(on: "broadcast.p.1"))
        XCTAssertNil(LiveRecordingMark.now(on: "series.1"))
    }
}

/// The list of recordings, and playing one.
@MainActor
final class LiveRecordingPlaybackTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_880_400)
    private var saved: [LiveScope: Data] = [:]
    private var keychain: [String: String] = [:]
    private var defaults: UserDefaults!
    private var store: LivePlaylistStore!
    private var recordings: LiveRecordings!
    private let service = StandInXtream()

    override func setUp() async throws {
        let name = "vivid-recordings-" + UUID().uuidString
        defaults = UserDefaults(suiteName: name)
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let scope = LiveScope(server: "server", profile: "one")
        LiveRecordingPlaces.defaults = defaults
        LiveRecordingPlaces.scope = { scope }
        service.account = #"{"user_info":{"auth":1,"status":"Active","message":"Dispatcharr XC API"},"server_info":{}}"#
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { scope }, now: { [now] in now }, client: service.client, disk: LivePlaylistDiskCache(folder: nil), load: { [weak self] in self?.saved[$0] },
            save: { [weak self] in self?.saved[$1] = $0 }, password: { [weak self] in self?.keychain[$0] }, savePassword: { [weak self] password, id in
                self?.keychain[id] = password
                return self != nil
            }, removePassword: { [weak self] in self?.keychain[$0] = nil }))
        let list = Self.list
        recordings = LiveRecordings(client: DispatcharrClient(send: { _ in (Data(list.utf8), 200) }), store: { [weak self] in self!.store }, scope: { scope }, now: { [now] in now })
    }

    override func tearDown() async throws {
        LiveRecordingPlaces.defaults = .standard
        LiveRecordingPlaces.scope = { LiveScope.current }
    }

    private static func one(_ id: Int, _ title: String, _ start: String, _ end: String, _ custom: String = "") -> String {
        #"{"id":\#(id),"channel":1,"start_time":"2027-01-\#(start):00Z","end_time":"2027-01-\#(end):00Z","custom_properties":{\#(custom)"program":{"title":"\#(title)"}}}"#
    }
    private static let list = "[" + [
        one(1, "Old", "01T08:00", "01T09:00", #""status":"completed","remux_success":true,"#), one(2, "Later", "02T12:00", "02T13:00"), one(3, "Sooner", "02T10:00", "02T11:00"),
        one(4, "New", "02T06:00", "02T07:00", #""status":"stopped","remux_success":true,"#), one(5, "On", "02T08:30", "02T09:30", #""status":"recording","#),
        one(6, "Nothing", "02T05:00", "02T06:00", #""status":"interrupted","#),
    ].joined(separator: ",") + "]"

    private func connected() async throws -> String {
        let playlist = try await store.add(.init(address: "http://tv.example:9191", username: "harbour", password: "tide-4417"))
        try store.connectRecording(.init(server: URL(string: "http://tv.example:9191")!, user: "harbour", access: .record), key: "harbour-key", to: playlist.id)
        await recordings.read(playlist.id)
        return playlist.id
    }

    func testTheListIsInOrder() async throws {
        _ = try await connected()
        let list = LiveRecordingList(store: store, recordings: recordings)
        XCTAssertEqual(list.sections.map(\.id), [.now, .scheduled, .recorded])
        XCTAssertEqual(list.sections.map { $0.rows.map(\.title) }, [["On"], ["Sooner", "Later"], ["New", "Nothing", "Old"]])
        XCTAssertEqual(list.rows.map(\.action), [.stop, .cancel, .cancel, .delete, .delete, .delete])
        XCTAssertEqual(list.rows.map(LiveRecordingList.press).map { $0 == .play }, [false, false, false, true, false, true])
        XCTAssertNil(list.rows[0].playlist, "one playlist isn't named")
    }

    /// Its own server gets its key and nobody else gets either.
    func testEachServerGetsOnlyItsOwnSignIn() async throws {
        let playlistID = try await connected(), token = RecordingPlayback.Token(playlistID: playlistID, id: 1, connection: recordings.connection(of: playlistID))
        XCTAssertEqual(RecordingPlayback.Token(token.text), token)
        let ready = try RecordingPlayback.prepare(token, startFromBeginning: false, override: nil, keepsOverride: false, store: store, recordings: recordings)
        let request = try XCTUnwrap(RecordingPlayback.request(for: ready.prepared.session, store: store) ?? nil)
        XCTAssertEqual(request.url.absoluteString, "http://tv.example:9191/api/channels/recordings/1/file/")
        XCTAssertEqual(request.headers, ["X-API-Key": "harbour-key"])
        XCTAssertFalse(request.url.absoluteString.contains("harbour-key"))
        XCTAssertEqual(ready.prepared.watchDetail.title, "Old")
        // A session that says it's one and asks for another address gets nothing.
        let session = ready.prepared.session
        let elsewhere = PlaybackSessionResponse(
            sessionId: session.sessionId, userId: nil, profileId: nil, mediaFileId: session.mediaFileId, playMethod: "direct", position: 0, isPaused: false,
            streamUrl: "http://other.example/file", audioTrackIndex: nil, durationSeconds: nil, timelineOffsetSeconds: 0, subtitleUrls: nil, playbackInfo: nil)
        XCTAssertTrue(RecordingPlayback.request(for: elsewhere, store: store) != nil)
        XCTAssertNil(RecordingPlayback.request(for: elsewhere, store: store) ?? nil)
        // Anything else is left to the media server.
        XCTAssertNil(RecordingPlayback.Token("a-download"))
        XCTAssertFalse(RecordingPlayback.save("a-download", position: 1, duration: 2, isFinished: false, recordings: recordings))
    }

    func testOneThatIsntFinishedOrHasGoneDoesntPlay() async throws {
        let playlistID = try await connected(), connection = recordings.connection(of: playlistID)
        func prepare(_ id: Int, _ connection: Int) throws -> OfflinePreparedPlayback {
            try RecordingPlayback.prepare(.init(playlistID: playlistID, id: id, connection: connection), startFromBeginning: false, override: nil, keepsOverride: false,
                                          store: store, recordings: recordings)
        }
        XCTAssertNoThrow(try prepare(1, connection))
        for id in [2, 5, 6, 99] { XCTAssertThrowsError(try prepare(id, connection), "\(id)") }
        XCTAssertThrowsError(try prepare(1, connection &+ 1), "another connection's")
        store.disconnectRecording(playlistID)
        XCTAssertThrowsError(try prepare(1, connection))
    }

    func testItCarriesOnWhereItWasLeft() async throws {
        let playlistID = try await connected(), token = RecordingPlayback.Token(playlistID: playlistID, id: 1, connection: recordings.connection(of: playlistID))
        func start(_ fromStart: Bool = false) throws -> Double {
            try RecordingPlayback.prepare(token, startFromBeginning: fromStart, override: nil, keepsOverride: false, store: store, recordings: recordings).prepared.session.position
        }
        XCTAssertEqual(try start(), 0)
        XCTAssertTrue(RecordingPlayback.save(token.text, position: 2460, duration: 3600, isFinished: false, recordings: recordings))
        XCTAssertEqual(try start(), 2460)
        XCTAssertEqual(try start(true), 0)
        let row = try XCTUnwrap(LiveRecordingList(store: store, recordings: recordings).rows.last)
        XCTAssertEqual(row.place?.left, 1140)
        // Finished, it begins again the next time.
        XCTAssertTrue(RecordingPlayback.save(token.text, position: 3590, duration: 3600, isFinished: true, recordings: recordings))
        XCTAssertEqual(try start(), 0)

        // Still playing while the playlist is connected to another server, it
        // says nothing of what that one calls by its number.
        let link = try XCTUnwrap(store.recordingLink(of: playlistID))
        // Only watching from now on, it's the same connection, and still saved.
        store.recordingAccessChanged(playlistID, to: .init(server: link.server, user: link.user, access: .watch))
        recordings.forget(playlistID)
        await recordings.read(playlistID)
        XCTAssertTrue(RecordingPlayback.save(token.text, position: 2460, duration: 3600, isFinished: false, recordings: recordings))
        XCTAssertEqual(try start(), 2460)
        XCTAssertTrue(RecordingPlayback.save(token.text, position: 3590, duration: 3600, isFinished: true, recordings: recordings))
        try store.connectRecording(link, key: "other-key", to: playlistID)
        recordings.forget(playlistID)
        await recordings.read(playlistID)
        XCTAssertTrue(RecordingPlayback.save(token.text, position: 900, duration: 3600, isFinished: false, recordings: recordings), "nor does a media server hear of it")
        XCTAssertEqual(LiveRecordingPlaces.all().count, 0)
        XCTAssertThrowsError(try start())
        let now = RecordingPlayback.Token(playlistID: playlistID, id: 1, connection: try XCTUnwrap(recordings.recordings(of: playlistID).first?.connection))

        // Nor does one whose playlist isn't connected any more.
        store.disconnectRecording(playlistID)
        XCTAssertTrue(RecordingPlayback.save(RecordingPlayback.Token(playlistID: playlistID, id: 1, connection: try XCTUnwrap(recordings.recordings(of: playlistID).first?.connection)).text,
                                             position: 900, duration: 3600, isFinished: false, recordings: recordings))
        XCTAssertEqual(LiveRecordingPlaces.all().count, 0)
        try store.connectRecording(link, key: "other-key", to: playlistID)

        // It goes with its playlist, whoever's turn it is, and with the account.
        XCTAssertTrue(RecordingPlayback.save(now.text, position: 2460, duration: 3600, isFinished: false, recordings: recordings))
        try await store.signIn(playlistID, .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(LiveRecordingPlaces.all().count, 0)
    }

    func testPlacesGoWithTheirProfile() throws {
        let (one, two) = (LiveScope(server: "server", profile: "one"), LiveScope(server: "server", profile: "two"))
        let recording = LiveRecording(id: 1, channel: 1, start: now, end: now + 3600, programme: nil, state: .recorded)
        for (scope, id) in [(one, "a"), (one, "b"), (two, "a")] {
            LiveRecordingPlaces.scope = { scope }
            LiveRecordingPlaces.set(.init(position: 60, duration: 3600), for: recording, in: id)
        }
        LiveRecordingPlaces.forget("a", one)
        XCTAssertEqual(LiveRecordingPlaces.all().count, 1, "the other profile's stay")
        LiveRecordingPlaces.scope = { one }
        XCTAssertNil(LiveRecordingPlaces.place(of: recording, in: "a"))
        XCTAssertNotNil(LiveRecordingPlaces.place(of: recording, in: "b"))
        LiveRecordingPlaces.removeAll(one)
        XCTAssertEqual(LiveRecordingPlaces.all().count, 0)
    }
}
