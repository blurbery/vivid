import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Add Playlist's page over a stand-in service: what a pasted link, a wrong
/// or slow login, leaving the page and a profile switch do to a login that's
/// being checked. Its settings and Keychain are in memory.
@MainActor
final class LiveSettingsModelTests: XCTestCase {
    private var service: StandInXtream!
    private var saved: [LiveScope: Data] = [:]
    private var passwords: [String: String] = [:]
    private var scope: LiveScope? = LiveScope(server: "server-a", profile: "one")
    private var folder: URL!

    private static let password = "tide-4417/é"
    private static let form = LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: password)

    override func setUp() async throws {
        service = StandInXtream(password: Self.password)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveSettingsModelTests-" + UUID().uuidString)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func makeStore() -> LivePlaylistStore {
        LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { [weak self] in self?.scope }, client: service.client, disk: LivePlaylistDiskCache(folder: folder),
            load: { [weak self] in self?.saved[$0] }, save: { [weak self] in self?.saved[$1] = $0 },
            password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return self != nil
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil }
        ))
    }

    private func makeModel(_ store: LivePlaylistStore, purpose: LiveAddPlaylistModel.Purpose = .add,
                           patience: Duration = .seconds(60)) -> LiveAddPlaylistModel {
        LiveAddPlaylistModel(purpose: purpose, store: store, scope: { [weak self] in self?.scope }, patience: patience)
    }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    /// Signing in shows what the login holds and saves nothing. Adding uses
    /// what was read, names the playlist after the server's host and leaves
    /// no password in the form.
    func testSigningInShowsWhatWasFoundThenAddsIt() async throws {
        let store = makeStore(), model = makeModel(store)
        XCTAssertFalse(model.canSignIn)
        model.form = Self.form
        XCTAssertTrue(model.canSignIn)
        XCTAssertEqual(model.suggestedName, "tv.example")
        model.signIn()
        XCTAssertEqual(model.phase, .checking)
        try await wait("what was found") { model.summary != nil }
        XCTAssertEqual(model.summary?.channelCount, 6)
        XCTAssertEqual(model.summary?.groupCount, 4)
        XCTAssertTrue(saved.isEmpty && passwords.isEmpty && store.playlists.isEmpty)
        let asked = service.requests.count

        model.add()
        try await wait("the playlist") { model.phase == .done }
        XCTAssertEqual(service.requests.count, asked, "What the check read is used")
        XCTAssertEqual(store.playlists.map(\.name), ["tv.example"])
        XCTAssertEqual(model.added, store.playlists.first)
        XCTAssertEqual(passwords.values.sorted(), [Self.password])
        XCTAssertEqual(model.form, LivePlaylistForm(), "Nothing typed is kept once it's added")
        // The form going off screen afterwards undoes nothing.
        model.foundDisappeared()
        model.formDisappeared()
        XCTAssertEqual(model.phase, .done)
        XCTAssertEqual(store.playlists.count, 1)
    }

    func testANameTypedIsUsed() async throws {
        let store = makeStore(), model = makeModel(store)
        model.form = Self.form
        model.signIn()
        try await wait("what was found") { model.summary != nil }
        model.name = "  Sunrise TV "
        model.add()
        try await wait("the playlist") { model.phase == .done }
        XCTAssertEqual(store.playlists.map(\.name), ["Sunrise TV"])
    }

    /// A link put into Server all at once fills the three fields, so the
    /// login doesn't stay on show in the address. One typed a letter at a
    /// time is left alone until it's submitted.
    func testALinkInServerFillsAllThreeFields() {
        let model = makeModel(makeStore())
        let link = "http://tv.example:8080/get.php?username=harbour&password=tide-4417&type=m3u_plus"
        model.form.address = link
        model.addressChanged(from: "", to: link)
        XCTAssertEqual(model.form, LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"))

        let typed = makeModel(makeStore())
        typed.form.address = link
        typed.addressChanged(from: String(link.dropLast()), to: link)
        XCTAssertEqual(typed.form.address, link)
        typed.addressSubmitted()
        XCTAssertEqual(typed.form.address, "http://tv.example:8080")
        XCTAssertEqual(typed.form.password, "tide-4417")

        // An address alone is only an address.
        let plain = makeModel(makeStore())
        plain.form.address = "tv.example:8080"
        plain.addressChanged(from: "", to: "tv.example:8080")
        XCTAssertEqual(plain.form, LivePlaylistForm(address: "tv.example:8080"))
        XCTAssertFalse(plain.takeLink("some words that were on the clipboard"))
    }

    /// A link with part of a login never leaves the login typed for another
    /// service to be sent to its server, nor its own on show in the address.
    func testALinkWithPartOfALoginClearsWhatWasTyped() {
        for (link, username, password) in [("http://other.example/get.php?username=ann&password=&type=m3u", "ann", ""),
                                           ("http://other.example/get.php?username=&password=secret", "", "secret")] {
            let model = makeModel(makeStore())
            model.form = Self.form
            XCTAssertTrue(model.canSignIn)
            let before = model.form.address
            model.form.address = link
            model.addressChanged(from: before, to: link)
            XCTAssertEqual(model.form, LivePlaylistForm(address: "http://other.example", username: username, password: password))
            XCTAssertFalse(model.canSignIn)
            // The address changed again, by itself, and the reason stays.
            model.addressChanged(from: link, to: model.form.address)
            XCTAssertEqual(model.failure, LiveSettingsCopy.listWithoutLogin)
            model.addressChanged(from: "http://other.example", to: "http://other.exampl")
            XCTAssertNil(model.failure)
            // The same link typed a letter at a time, or pasted over an
            // address as long as it is: it's seen to before anything is sent.
            for before in [String(link.dropLast()), String(repeating: "x", count: link.count)] {
                let typed = makeModel(makeStore())
                typed.form = Self.form
                typed.form.address = link
                typed.addressChanged(from: before, to: link)
                typed.signIn()
                XCTAssertEqual(typed.form, LivePlaylistForm(address: "http://other.example", username: username, password: password))
                XCTAssertEqual(typed.phase, .entering)
            }
            // The same again by Paste Link.
            let pasted = makeModel(makeStore())
            pasted.form = Self.form
            XCTAssertFalse(pasted.takeLink(link))
            pasted.refuseLink(link)
            XCTAssertEqual(pasted.form, LivePlaylistForm(address: "http://other.example", username: username, password: password))
            pasted.addressChanged(from: before, to: pasted.form.address)
            XCTAssertEqual(pasted.failure, LiveSettingsCopy.listWithoutLogin)
        }
    }

    /// A refused login is said plainly, with nothing of the login in the
    /// words, and what was typed stays to be put right.
    func testALoginThatIsRefusedStaysOnTheForm() async throws {
        let model = makeModel(makeStore())
        model.form = Self.form
        model.form.password = "not-the-password"
        model.signIn()
        try await wait("the answer") { model.failure != nil }
        XCTAssertEqual(model.phase, .entering)
        XCTAssertEqual(model.failure, LiveSettingsCopy.failure(LivePlaylistError.wrongLogin))
        XCTAssertEqual(model.form.username, "harbour")
        for secret in ["not-the-password", "harbour", "tv.example"] {
            XCTAssertFalse(model.failure?.contains(secret) ?? true, secret)
        }
        XCTAssertTrue(saved.isEmpty && passwords.isEmpty)

        service.isDown = true
        model.form.password = Self.password
        model.signIn()
        XCTAssertNil(model.failure, "The last answer goes as the next check starts")
        try await wait("the answer") { model.failure != nil }
        XCTAssertEqual(model.failure, LiveSettingsCopy.failure(LivePlaylistError.unreachable))

        // Nothing to sign in with is said without asking anyone.
        let asked = service.requests.count
        model.form = LivePlaylistForm(address: "tv.example")
        model.signIn()
        XCTAssertEqual(model.failure, LiveSettingsCopy.failure(LivePlaylistError.notALogin))
        XCTAssertEqual(service.requests.count, asked)
    }

    func testASlowLoginSaysItIsStillWaiting() async throws {
        service.beforeAnswer = { Thread.sleep(forTimeInterval: 0.08) }
        let model = makeModel(makeStore(), patience: .milliseconds(20))
        model.form = Self.form
        model.signIn()
        XCTAssertFalse(model.isSlow)
        try await wait("the slow note") { model.isSlow }
        XCTAssertEqual(model.phase, .checking)
        try await wait("what was found") { model.summary != nil }
        XCTAssertFalse(model.isSlow)
    }

    /// Leaving while the login is being checked stops it: nothing is saved,
    /// and the answer that comes back late changes nothing.
    func testLeavingWhileALoginIsCheckedSavesNothing() async throws {
        service.beforeAnswer = { Thread.sleep(forTimeInterval: 0.05) }
        let store = makeStore(), model = makeModel(store)
        model.form = Self.form
        model.signIn()
        try await wait("the first request") { !self.service.requests.isEmpty }
        model.formDisappeared()
        XCTAssertEqual(model.phase, .entering)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(model.phase, .entering)
        XCTAssertNil(model.summary)
        XCTAssertNil(model.failure)
        XCTAssertTrue(saved.isEmpty && passwords.isEmpty && store.playlists.isEmpty)

        // Going back from what was found puts the form back as it was typed.
        service.beforeAnswer = nil
        model.signIn()
        try await wait("what was found") { model.summary != nil }
        model.formDisappeared()
        XCTAssertNotNil(model.summary, "The form is only covered by what was found")
        model.foundDisappeared()
        XCTAssertEqual(model.phase, .entering)
        XCTAssertEqual(model.form, Self.form)
    }

    /// Another profile taking over part-way gets none of it: not the
    /// playlist, and not what the first profile typed.
    func testAnotherProfileTakingOverGetsNothing() async throws {
        let store = makeStore(), model = makeModel(store)
        model.form = Self.form
        model.signIn()
        try await wait("what was found") { model.summary != nil }
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertTrue(model.isOrphaned)
        model.add()
        XCTAssertNotEqual(model.phase, .adding)
        model.scopeChanged()
        XCTAssertEqual(model.phase, .entering)
        XCTAssertEqual(model.form, LivePlaylistForm())
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(saved.isEmpty && passwords.isEmpty && store.playlists.isEmpty)

        // The same while the login is still being checked, with nobody
        // telling the page.
        scope = LiveScope(server: "server-a", profile: "one")
        service.beforeAnswer = { Thread.sleep(forTimeInterval: 0.05) }
        let second = makeModel(store)
        second.form = Self.form
        second.signIn()
        try await wait("the first request") { self.service.requests.count > 3 }
        scope = LiveScope(server: "server-a", profile: "two")
        try await wait("the form to empty") { second.form == LivePlaylistForm() }
        XCTAssertEqual(second.phase, .entering)
        XCTAssertNil(second.summary)
        XCTAssertTrue(saved.isEmpty && passwords.isEmpty && store.playlists.isEmpty)
    }

    /// Sign In Again opens on the playlist's address and username, never its
    /// password, and keeps the playlist and its name.
    func testSigningInAgainKeepsThePlaylist() async throws {
        let store = makeStore()
        let playlist = try await store.add(Self.form, name: "Sunrise TV")
        service.password = "new-password"
        let model = makeModel(store, purpose: .signIn(playlistID: playlist.id))
        XCTAssertEqual(model.form, LivePlaylistForm(address: "http://tv.example:8080", username: "harbour"))
        XCTAssertFalse(model.canSignIn)
        model.form.password = "new-password"
        model.signIn()
        try await wait("the new login") { model.phase == .done }
        XCTAssertNil(model.summary)
        XCTAssertEqual(store.playlists, [playlist])
        XCTAssertEqual(passwords, [playlist.id: "new-password"])
        XCTAssertEqual(model.form, LivePlaylistForm())
    }

    /// Each reason an external guide can't be used has words of its own.
    func testEveryGuideProblemHasItsOwnWords() {
        let problems: [LiveExternalGuideProblem] = [.notAnAddress, .unreachable, .refused, .notAGuide, .unsupported, .tooLarge,
                                                    .noMatches, .outOfDate, .notSaved]
        XCTAssertEqual(Set(problems.map { LiveSettingsCopy.failure($0) }).count, 9)
    }

    /// Account Ends: the date, Never when the service gives none, and
    /// Expired once the date has passed or the service says the account is
    /// off, whatever date it still gives.
    func testAccountEndsSaysNeverADateOrExpired() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ahead = now.addingTimeInterval(86_400), past = now.addingTimeInterval(-86_400)
        XCTAssertEqual(LiveAccountEnd(expires: nil, now: now), .never)
        XCTAssertEqual(LiveAccountEnd(expires: ahead, now: now), .on(ahead))
        XCTAssertEqual(LiveAccountEnd(expires: past, now: now), .expired(past))
        XCTAssertEqual(LiveAccountEnd(expires: past, problem: .expired, now: now), .expired(past))
        XCTAssertEqual(LiveAccountEnd(expires: ahead, problem: .expired, now: now), .expired(nil))
        XCTAssertEqual(LiveAccountEnd(expires: nil, problem: .expired, now: now), .expired(nil))
        XCTAssertEqual(LiveAccountEnd(expires: ahead, problem: .unreachable, now: now), .on(ahead))
        // Not known: no row at all, unless the service says it's over.
        XCTAssertNil(LiveAccountEnd(expires: nil, isUnknown: true, now: now))
        XCTAssertEqual(LiveAccountEnd(expires: nil, isUnknown: true, problem: .expired, now: now), .expired(nil))
        XCTAssertFalse(LiveAccountEnd.never.isExpired || LiveAccountEnd.on(ahead).isExpired)
        XCTAssertTrue(LiveAccountEnd.expired(nil).isExpired && LiveAccountEnd.expired(past).isExpired)

        XCTAssertEqual(LiveSettingsCopy.accountEnds(.on(ahead)), ahead.formatted(date: .long, time: .omitted))
        XCTAssertTrue(LiveSettingsCopy.accountEnds(.expired(past)).contains(past.formatted(date: .long, time: .omitted)))
        XCTAssertEqual(Set([LiveAccountEnd.never, .on(ahead), .expired(past), .expired(nil)].map { LiveSettingsCopy.accountEnds($0) }).count, 4)
    }

    /// Hidden Channels follows the playlist: a new name, a channel that has
    /// gone, and a number that means another channel since.
    func testHiddenRowsAreTheChannelsThereAreNow() {
        func channel(_ stream: Int, _ name: String) -> LiveBroadcast { LiveBroadcast(playlistID: "p", streamID: stream, name: name) }
        let one = channel(1, "One"), two = channel(2, "Two"), three = channel(3, "Three")
        func rows(_ listed: [LiveBroadcast], hidden: [LiveBroadcast], now: [LiveBroadcast]) -> [LiveBroadcast] {
            LiveHiddenRows.current(listed, hidden: hidden, in: { id in now.first { $0.id == id } })
        }
        XCTAssertEqual(rows([], hidden: [one, two], now: [one, two, three]), [one, two])
        XCTAssertEqual(rows([one, two], hidden: [two, three], now: [one, two, three]), [one, two, three], "One shown again stays")
        let renamed = channel(2, "Two HD")
        XCTAssertEqual(rows([one, two], hidden: [renamed], now: [channel(1, "Elsewhere"), renamed]), [renamed])
        XCTAssertEqual(rows([one, two], hidden: [], now: [two]), [two])
    }
}
