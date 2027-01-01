import OSLog
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The store over a stand-in service, with its settings and Keychain in
/// memory and its lists in a folder of its own.
@MainActor
final class LivePlaylistStoreTests: XCTestCase {
    private var service: StandInXtream!
    private var saved: [LiveScope: Data] = [:]
    private var passwords: [String: String] = [:]
    private var scope: LiveScope? = LiveScope(server: "server-a", profile: "one")
    private var folder: URL!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var isOn = true
    private var library: [LiveChannel] = []

    private static let password = "tide-4417/é"
    private static let form = LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: password)

    override func setUp() async throws {
        service = StandInXtream(password: Self.password)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("LivePlaylistStoreTests-" + UUID().uuidString)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private var environment: LivePlaylistEnvironment {
        LivePlaylistEnvironment(
            scope: { [weak self] in self?.scope }, isOn: { [weak self] in self?.isOn ?? false }, now: { [weak self] in self?.now ?? Date() },
            client: service.client, disk: LivePlaylistDiskCache(folder: folder),
            load: { [weak self] in self?.saved[$0] }, save: { [weak self] in self?.saved[$1] = $0 },
            password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return self != nil
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil }, library: { [weak self] in self?.library ?? [] }
        )
    }

    private func makeStore() -> LivePlaylistStore { LivePlaylistStore(environment: environment) }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
    }

    private func assertProblem(_ problem: LivePlaylistError, _ form: LivePlaylistForm = form, line: UInt = #line) async {
        do {
            _ = try await makeStore().check(form)
            XCTFail("It should have thrown", line: line)
        } catch { XCTAssertEqual(error as? LivePlaylistError, problem, line: line) }
    }

    // MARK: Adding

    func testCheckingSavesNothingAndAddingAsksOnlyOnce() async throws {
        let store = makeStore()
        XCTAssertEqual(store.playlists, [])
        XCTAssertTrue(service.requests.isEmpty)
        let summary = try await store.check(Self.form)
        XCTAssertEqual(summary, LivePlaylistSummary(channelCount: 6, groupCount: 4, expires: Date(timeIntervalSince1970: 1_900_000_000), maxConnections: 1))
        XCTAssertTrue(saved.isEmpty && passwords.isEmpty && store.playlists.isEmpty)
        XCTAssertEqual(service.requests.count, 3)

        let playlist = try await store.add(Self.form)
        XCTAssertEqual(service.requests.count, 3, "What the check read is used")
        XCTAssertEqual(store.playlists, [playlist])
        XCTAssertEqual(passwords, [playlist.id: Self.password])
        XCTAssertEqual(store.status(of: playlist.id), .ready)
        XCTAssertEqual(store.groups(in: playlist.id).map(\.name), ["### NEWS ###", "UK| Sport", "Docks", "UK| Sport"])
        XCTAssertEqual(store.broadcasts(in: .playlist(id: playlist.id)).map(\.name), ["Harbour One", "Harbour Two", "## X ##", "Lantern", "Tide", "Gull"])
        XCTAssertEqual(store.broadcasts(in: .group(playlistID: playlist.id, groupID: "4")).map(\.name), ["Tide", "Gull"])

        // The same account again takes over the one that's here.
        let again = try await store.add(Self.form, name: "Mine")
        XCTAssertEqual(again.id, playlist.id)
        XCTAssertEqual(store.playlists.map(\.name), ["Mine"])
    }

    func testWhatIsWrongWithALogin() async throws {
        await assertProblem(.notALogin, .init(address: "http://tv.example", username: "", password: ""))
        await assertProblem(.wrongLogin, .init(address: "http://tv.example", username: "harbour", password: "no"))
        service.account = #"{"user_info":{"auth":1,"status":"Expired","exp_date":"1000"}}"#
        await assertProblem(.expired)
        service.account = "<html>A web page</html>"
        await assertProblem(.unreachable)
        service.account = nil
        service.channels = [["stream_id": 1, "name": "##### NOTHING #####"]]
        await assertProblem(.noLiveChannels)
        service.isDown = true
        await assertProblem(.unreachable)
    }

    /// Typed without http or https, both are tried, and a clear answer from
    /// the first is the answer.
    /// Listed twice under one number, the first is the one that's kept, and
    /// here that's a heading.
    func testAChannelTheListLeavesOutIsntCounted() async {
        service.channels = [["stream_id": 1, "name": "### SPORT ###"], ["stream_id": 1, "name": "Harbour One"]]
        await assertProblem(.noLiveChannels)
    }

    func testHTTPSIsTriedFirst() async throws {
        var form = Self.form
        form.address = "tv.example:8080"
        service.refusedScheme = "https"
        let playlist = try await makeStore().add(form)
        XCTAssertEqual(playlist.server.absoluteString, "http://tv.example:8080")
        XCTAssertEqual(service.requests.map { $0.scheme ?? "" }, ["https", "http", "http", "http"])

        service.refusedScheme = nil
        service.clear()
        form.password = "wrong"
        await assertProblem(.wrongLogin, form)
        XCTAssertEqual(service.requests.compactMap(\.scheme), ["https"])

        // Once it has taken the login over https, a list that fails is no
        // reason to send the login again without it.
        service.clear()
        form.password = Self.password
        service.failsLists = true
        await assertProblem(.unreachable, form)
        XCTAssertEqual(Set(service.requests.compactMap(\.scheme)), ["https"])
    }

    /// A moment with nobody signed in doesn't lose a viewer's place in Live.
    /// Another profile's turn does.
    func testTheSectionIsKeptForTheSameViewer() async throws {
        let store = makeStore(), mine = scope, playlist = try await store.add(Self.form)
        store.choose(.playlist(id: playlist.id))
        scope = nil
        XCTAssertEqual(store.section, .library)
        scope = mine
        XCTAssertEqual(store.section, .group(playlistID: playlist.id, groupID: "2"))
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertEqual(store.section, .library)
        scope = mine
        XCTAssertEqual(store.section, .library)
        // One that's been removed isn't gone back to.
        store.choose(.playlist(id: playlist.id))
        store.remove(playlist.id)
        scope = nil
        XCTAssertEqual(store.section, .library)
        scope = mine
        XCTAssertEqual(store.section, .library)
    }

    func testAnotherProfileNeverSeesThem() async throws {
        let store = makeStore(), mine = scope
        let playlist = try await store.add(Self.form)
        store.setFavourite(try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first).id, true)
        store.choose(.playlist(id: playlist.id))
        XCTAssertEqual(store.section, .group(playlistID: playlist.id, groupID: "2"))

        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertEqual(store.section, .library)
        XCTAssertTrue(store.playlists.isEmpty && store.favourites.isEmpty)
        XCTAssertEqual(store.broadcasts(in: .playlist(id: playlist.id)), [])
        store.choose(.playlist(id: playlist.id))
        XCTAssertEqual(store.section, .library)

        scope = mine
        XCTAssertEqual(store.playlists, [playlist])
        XCTAssertEqual(store.favourites.count, 1)
        XCTAssertEqual(store.section, .library)

        service.clear()
        // One that was being added when the profile changed belongs to nobody.
        let answers = HeldAnswers()
        service.beforeAnswer = { answers.wait() }
        var other = Self.form
        other.address = "http://other.example"
        let form = other, adding = Task { try await store.add(form) }
        try await wait("the first request") { answers.hasArrived }
        scope = LiveScope(server: "server-a", profile: "two")
        answers.open()
        do {
            _ = try await adding.value
            XCTFail("It should have thrown")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(store.playlists, [])
        XCTAssertEqual(passwords.count, 1)
    }

    /// Add to Live can be pressed as the profile changes. What was checked for
    /// one is never added to the other.
    func testALoginCheckedForAnotherProfileIsntAdded() async throws {
        let store = makeStore(), mine = scope
        _ = try await store.check(Self.form)
        scope = LiveScope(server: "server-a", profile: "two")
        do {
            _ = try await store.add(Self.form)
            XCTFail("It should have thrown")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(store.playlists.isEmpty && passwords.isEmpty && saved.isEmpty)
        scope = mine
        _ = try await store.add(Self.form)
        XCTAssertEqual(store.playlists.count, 1)
    }

    /// Added again while the service turns its categories away, a playlist
    /// keeps the ones it had.
    func testAddingAgainKeepsTheCategories() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        service.refusesGroups = true
        let again = try await store.add(Self.form)
        XCTAssertEqual(again.id, playlist.id)
        XCTAssertEqual(store.groups(in: playlist.id).count, 4)
    }

    // MARK: Lists

    func testASavedListOpensWithoutTheService() async throws {
        let playlist = try await makeStore().add(Self.form)
        service.clear()
        service.isDown = true
        now += 3600
        let store = makeStore()
        XCTAssertEqual(store.section, .library, "Live always opens on Vivid's own channels")
        XCTAssertEqual(store.status(of: playlist.id), .loading)
        store.choose(.playlist(id: playlist.id))
        try await wait("the saved list") { store.status(of: playlist.id) == .ready }
        XCTAssertEqual(store.broadcasts(in: .playlist(id: playlist.id)).count, 6)
        XCTAssertTrue(service.requests.isEmpty)
        let found = await store.search("lantern")
        XCTAssertEqual(found.map(\.name), ["Lantern"])

        // A day later it's read again. That fails, so the old one stays, and
        // it isn't asked for again at every look.
        now += 24 * 3600
        store.sidebarOpened()
        try await wait("the failed reading") { store.problem(with: playlist.id) != nil }
        XCTAssertEqual(store.problem(with: playlist.id), .unreachable)
        XCTAssertEqual(store.status(of: playlist.id), .ready)
        XCTAssertEqual(store.broadcasts(in: .playlist(id: playlist.id)).count, 6)
        let asked = service.requests.count
        store.sidebarOpened()
        store.open(playlist.id)
        XCTAssertFalse(store.isRefreshing(playlist.id))
        XCTAssertEqual(service.requests.count, asked)

        service.isDown = false
        service.channels = [["stream_id": 50, "name": "New", "category_id": "2"]]
        await store.refresh(playlist.id)
        XCTAssertNil(store.problem(with: playlist.id))
        XCTAssertEqual(store.broadcasts(in: .playlist(id: playlist.id)).map(\.name), ["New"])
        // An empty answer doesn't clear a list that had something in it.
        service.channels = []
        await store.refresh(playlist.id)
        XCTAssertEqual(store.problem(with: playlist.id), .noLiveChannels)
        XCTAssertEqual(store.broadcasts(in: .playlist(id: playlist.id)).map(\.name), ["New"])
    }

    func testAPasswordThatStopsWorking() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        let channel = try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first)
        store.setFavourite(channel.id, true)
        service.password = "new"
        await store.refresh(playlist.id)
        XCTAssertEqual(store.problem(with: playlist.id), .wrongLogin)
        XCTAssertEqual(store.status(of: playlist.id), .ready)
        var form = Self.form
        form.password = "new"
        try await store.signIn(playlist.id, form)
        XCTAssertNil(store.problem(with: playlist.id))
        XCTAssertEqual(passwords, [playlist.id: "new"])
        XCTAssertEqual(store.favourites.map(\.id), [channel.id])

        // Gone from the Keychain, as after a restore to another device.
        passwords = [:]
        await store.refresh(playlist.id)
        XCTAssertEqual(store.problem(with: playlist.id), .wrongLogin)
        let streams = await store.streams(for: channel)
        XCTAssertEqual(streams, [])
    }

    func testNothingIsReadWhileTheTabIsOff() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        service.clear()
        isOn = false
        now += 48 * 3600
        store.sidebarOpened()
        await store.refresh(playlist.id)
        store.guide.show(store.broadcasts(in: .playlist(id: playlist.id)).map(\.id))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(service.requests.isEmpty)
        store.guide.stop()
    }

    func testRemovingTakesEverythingWithIt() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        let channel = try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first)
        store.setFavourite(channel.id, true)
        store.choose(.group(playlistID: playlist.id, groupID: "4"))
        try await wait("the saved list") { !self.savedFiles().isEmpty }
        // Being read as it's removed, it doesn't come back.
        service.beforeAnswer = { Thread.sleep(forTimeInterval: 0.05) }
        let reading = Task { await store.refresh(playlist.id) }
        try await wait("the reading") { store.isRefreshing(playlist.id) }
        store.remove(playlist.id)
        await reading.value
        XCTAssertTrue(store.playlists.isEmpty && store.favourites.isEmpty && passwords.isEmpty)
        XCTAssertEqual(store.section, .library)
        // All that's kept is that it was removed, for the other devices.
        let left = String(decoding: try XCTUnwrap(saved[scope!]), as: UTF8.self)
        XCTAssertFalse(left.contains("tv.example") || left.contains("harbour") || left.contains("Harbour"), left)
        try await wait("the saved list to go") { self.savedFiles().isEmpty }
        let streams = await store.streams(for: channel)
        XCTAssertEqual(streams, [])
    }

    func testRemovingAProfileTakesItsPlaylists() async throws {
        let playlist = try await makeStore().add(Self.form), mine = scope!
        scope = LiveScope(server: "server-a", profile: "two")
        let other = try await makeStore().add(Self.form)
        LivePlaylistStore.removeAll(server: "server-a", profile: "one", environment: environment)
        XCTAssertNil(saved[mine])
        XCTAssertNil(passwords[playlist.id])
        XCTAssertNotNil(passwords[other.id])
        XCTAssertNotNil(saved[scope!])
    }

    /// Two cards can be for one profile, and its playlists are both's.
    func testRemovingOneCardLeavesThePlaylistsTheOtherUses() async throws {
        let playlist = try await makeStore().add(Self.form), mine = scope!
        let profile = UserProfile(id: "one", name: "viewer", avatarEmoji: nil, hasPin: false, isChild: false, isPrimary: true)
        let cards = ["a", "b"].map { TVSavedAccount(id: $0, serverID: "server-a", userID: $0, username: $0, profile: profile, requiresLogin: false) }
        try await wait("its list") { !self.savedFiles().isEmpty }
        let kept = saved[mine]
        LivePlaylistStore.removeAll(of: cards[0], accounts: cards, deleting: [VividCloudAccountIdentity.key(for: cards[0])], environment: environment)
        XCTAssertEqual(saved[mine], kept)
        XCTAssertEqual(passwords[playlist.id], Self.password)
        XCTAssertFalse(savedFiles().isEmpty)
        LivePlaylistStore.removeAll(of: cards[1], accounts: [cards[1]], deleting: [VividCloudAccountIdentity.key(for: cards[1])], environment: environment)
        XCTAssertNil(saved[mine])
        XCTAssertNil(passwords[playlist.id])
    }

    // MARK: Sorting and favourites

    func testSortingIsRememberedAndUndoesExactly() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        let order = store.groups(in: playlist.id).map(\.id)
        XCTAssertEqual(store.sort(of: playlist.id), .playlist)
        store.setSort(.name, of: playlist.id)
        XCTAssertEqual(store.groups(in: playlist.id).map(\.id).filter { $0 != "1" }, ["3", "2", "4"])
        let again = makeStore()
        again.open(playlist.id)
        try await wait("the saved list") { again.status(of: playlist.id) == .ready }
        XCTAssertEqual(again.sort(of: playlist.id), .name)
        XCTAssertEqual(again.groups(in: playlist.id).map(\.id).filter { $0 != "1" }, ["3", "2", "4"])
        await again.refresh(playlist.id)
        XCTAssertEqual(again.sort(of: playlist.id), .name)
        again.setSort(.playlist, of: playlist.id)
        XCTAssertEqual(again.groups(in: playlist.id).map(\.id), order)
    }

    func testFavouritesOfBothKinds() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        let own = LiveChannel(source: .series(id: "s1"), sourceName: "Mine", seed: 1, anchor: now)
        library = [own]
        let channels = store.broadcasts(in: .playlist(id: playlist.id))
        for id in [channels[0].id, own.id, channels[4].id, channels[4].id, "broadcast.\(playlist.id).999", "broadcast.other.1"] {
            store.setFavourite(id, true)
        }
        XCTAssertEqual(store.favourites.map(\.id), [channels[0].id, own.id, channels[4].id])
        XCTAssertTrue(store.isFavourite(own.id))
        store.moveFavourite(channels[4].id, by: -1)
        store.moveFavourite(channels[4].id, by: 5)
        XCTAssertEqual(store.favourites.map(\.id), [channels[0].id, channels[4].id, own.id])

        // A channel left out of one reading, and one of Vivid's own taken off
        // for a while, keep their places.
        service.channels = [["stream_id": 2, "name": "Harbour Two"]]
        await store.refresh(playlist.id)
        library = []
        XCTAssertEqual(store.favourites.map(\.id), [channels[0].id, channels[4].id])
        XCTAssertEqual(store.broadcast(channels[0].id)?.name, "Harbour One")
        store.moveFavourite(channels[0].id, by: 1)
        library = [own]
        service.channels = [["stream_id": 1, "name": "Harbour 1", "category_id": "2"]]
        await store.refresh(playlist.id)
        XCTAssertEqual(store.favourites.map(\.id), [channels[4].id, channels[0].id, own.id])
        XCTAssertEqual(store.broadcasts(in: .favourites).map(\.name), ["Tide", "Harbour 1"])
        store.setFavourite(own.id, false)
        XCTAssertEqual(makeStore().favourites.map(\.id), [channels[4].id, channels[0].id])
    }

    func testSortingFavouritesKeepsTheViewersOwnOrder() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        let own = LiveChannel(source: .series(id: "s1"), sourceName: "Éclair", seed: 1, anchor: now)
        library = [own]
        let id: (Int) -> String = { "broadcast.\(playlist.id).\($0)" }
        // Tide, Éclair, Gull and Lantern, a minute apart.
        for one in [id(5), own.id, id(6), id(4)] {
            store.setFavourite(one, true)
            now += 60
        }
        func names(_ store: LivePlaylistStore) -> [String] { store.favourites.map(\.name) }
        XCTAssertEqual(store.favouriteSort, .custom)
        XCTAssertEqual(names(store), ["Tide", "Éclair", "Gull", "Lantern"])
        store.moveFavourite(id(4), to: 0)
        store.moveFavourite(id(5), to: 9)
        store.moveFavourite(id(6), to: 1)
        XCTAssertEqual(names(store), ["Lantern", "Gull", "Éclair", "Tide"])

        store.setFavouriteSort(.name)
        XCTAssertEqual(names(store), ["Éclair", "Gull", "Lantern", "Tide"])
        store.moveFavourite(id(5), to: 0)
        store.setFavouriteSort(.added)
        XCTAssertEqual(names(store), ["Lantern", "Gull", "Éclair", "Tide"])
        store.moveFavourite(id(5), by: -1)
        // Added while it's sorted another way, it still goes last in the
        // viewer's own order.
        store.setFavourite(id(1), true)
        XCTAssertEqual(names(store).first, "Harbour One")

        let again = makeStore()
        XCTAssertEqual(again.favouriteSort, .added)
        XCTAssertEqual(names(again).first, "Harbour One")
        again.setFavouriteSort(.custom)
        XCTAssertEqual(names(again), ["Lantern", "Gull", "Éclair", "Tide", "Harbour One"])

        // Left out of one reading, it keeps its place in every order.
        service.channels = [["stream_id": 1, "name": "Harbour One"]]
        await again.refresh(playlist.id)
        XCTAssertEqual(names(again), ["Lantern", "Gull", "Éclair", "Tide", "Harbour One"])
        // One of Vivid's own that isn't there just now keeps its place too.
        library = []
        again.moveFavourite(id(1), to: 0)
        library = [own]
        XCTAssertEqual(names(again), ["Harbour One", "Lantern", "Gull", "Éclair", "Tide"])
        scope = LiveScope(server: "server-a", profile: "two")
        XCTAssertEqual(again.favouriteSort, .custom)
    }

    /// Favourites saved before dates were kept count as the oldest.
    func testFavouritesWithNoDate() async throws {
        let store = makeStore(), playlist = try await store.add(Self.form)
        for stream in [4, 5] { store.setFavourite("broadcast.\(playlist.id).\(stream)", true) }
        var document = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(saved[scope!])) as? [String: Any])
        document["favourites"] = (document["favourites"] as? [[String: Any]])?.map { $0.filter { $0.key != "addedAt" } }
        saved[scope!] = try JSONSerialization.data(withJSONObject: document)
        let again = makeStore()
        again.open(playlist.id)
        try await wait("the saved list") { again.status(of: playlist.id) == .ready }
        again.setFavourite("broadcast.\(playlist.id).6", true)
        again.setFavouriteSort(.added)
        XCTAssertEqual(again.favourites.map(\.name), ["Gull", "Lantern", "Tide"])
    }

    // MARK: Guide

    private func makeGuide(_ count: Int = 40, reads: @escaping @MainActor (LiveBroadcast) async throws -> [XtreamListing]) -> (LivePlaylistGuide, [String]) {
        let channels = (1...count).map { LiveBroadcast(playlistID: "p", streamID: $0, name: "Channel \($0)") }
        let byID = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, $0) })
        let guide = LivePlaylistGuide(source: .init(
            channel: { byID[$0] }, hasGuide: { $0.streamID != 5 }, read: reads, isOn: { [weak self] in self?.isOn ?? false },
            now: { [weak self] in self?.now ?? Date() }
        ), settle: .milliseconds(20))
        return (guide, channels.map(\.id))
    }

    private func listing(_ minutes: Int, _ length: Int, _ title: String) -> XtreamListing {
        let start = Int(now.timeIntervalSince1970) + minutes * 60
        return XtreamListing(start: start, end: start + length * 60, title: title, overview: nil)
    }

    /// A guide of one channel, named for an event `minutes` from now, whose
    /// whole guide is `listings`. No service is asked for anything.
    private func eventGuide(_ name: String, in minutes: Int = 0, _ listings: [XtreamListing] = [], listed: @escaping @MainActor () -> ClosedRange<Date>? = { nil }) -> (LivePlaylistGuide, String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "d MMM hh:mm a 'UTC'"
        let channel = LiveBroadcast(playlistID: "p", streamID: 1, name: name.replacingOccurrences(of: "#", with: formatter.string(from: now + Double(minutes * 60))))
        let guide = LivePlaylistGuide(source: .init(
            channel: { $0 == channel.id ? channel : nil }, hasGuide: { _ in !listings.isEmpty }, listedAt: { _ in listed() }, read: { _ in [] },
            isOn: { true }, now: { [weak self] in self?.now ?? Date() }, version: { $1 == .own && !listings.isEmpty ? 1 : 0 },
            brief: { _, kind, _ in kind == .own ? listings : [] }, listings: { _, kind in kind == .own ? listings : [] }
        ), settle: .milliseconds(10))
        return (guide, channel.id)
    }

    private func shown(_ guide: LivePlaylistGuide, _ id: String, hours: Double = 12) -> [String] {
        guide.programmes(id, from: now, to: now + hours * 3600).filter { !$0.isFiller }.map {
            "\(Int($0.start.timeIntervalSince(now) / 60)) to \(Int($0.end.timeIntervalSince(now) / 60)) \($0.title.title)" + ($0.eventChannel.map { " on \($0)" } ?? "")
        }
    }

    /// The name of a channel with no guide is its guide.
    func testAnEventInANameIsPutInTheGuide() throws {
        now = Date(timeIntervalSince1970: 1_798_706_400)
        let (guide, id) = eventGuide("NBA 04: Reds vs. Blues @ #", in: 60)
        XCTAssertEqual(shown(guide, id), ["60 to 240 Reds vs. Blues on NBA 04"])
        XCTAssertNil(guide.programme(id, at: now).flatMap { $0.isFiller ? nil : $0 })
        XCTAssertEqual(guide.programme(id, at: now + 3600)?.eventChannel, "NBA 04")
        XCTAssertEqual(guide.event(id)?.stage(at: now), .upcoming)
        now += 2 * 3600
        XCTAssertEqual(guide.programme(id, at: now)?.title.title, "Reds vs. Blues")
        now += 2 * 3600
        XCTAssertEqual(shown(guide, id), [])
        XCTAssertEqual(guide.event(id)?.stage(at: now), .over, "It keeps its name, and nothing else is known")
    }

    /// A guide that's for events too is often behind the name, or a channel
    /// out. Its own entry for the event says what it's about, and no other.
    func testANameIsBelievedOverAGuideForEvents() throws {
        now = Date(timeIntervalSince1970: 1_798_706_400)
        func entry(_ title: String) -> XtreamListing {
            var entry = listing(-30, 240, title)
            entry.overview = "From the arena."
            return entry
        }
        for (title, overview) in [("No Event Today", nil), ("NBA: Blues at Reds\u{1D38}", "From the arena."), ("NBA: Greens at Golds", nil), ("Live in 9 days: Reds @ Blues", nil), ("News", nil)] as [(String, String?)] {
            let (guide, id) = eventGuide("NBA 04: Reds vs. Blues @ #", [entry(title), listing(210, 240, "Signing Off")])
            XCTAssertEqual(shown(guide, id), ["0 to 180 Reds vs. Blues on NBA 04"], title)
            XCTAssertEqual(guide.event(id)?.overview, overview, title)
            XCTAssertEqual(guide.programme(id, at: now)?.title.overview, overview, title)
        }
    }

    /// A time with no day is on the day its list was read, so another reading
    /// of the same name can move it.
    func testAnEventWithNoDayFollowsItsList() throws {
        // 8 pm in New York, on 30 December.
        now = Date(timeIntervalSince1970: 1_798_678_800)
        var listed = (now - 24 * 3600)...(now - 24 * 3600)
        let (guide, id) = eventGuide("LIVE EVENT 02 - 8pm Harbour Slam") { listed }
        XCTAssertEqual(guide.event(id)?.stage(at: now), .over)
        let revision = guide.revision(id)
        guide.channelsChanged()
        XCTAssertEqual(guide.revision(id), revision)
        listed = (now - 3600)...now
        guide.channelsChanged()
        XCTAssertGreaterThan(guide.revision(id), revision)
        XCTAssertEqual(shown(guide, id), ["0 to 240 Harbour Slam on LIVE EVENT 02"])
        // The same list a day on: nothing changed but the day.
        let tonight = guide.revision(id)
        guide.listReadAgain()
        XCTAssertEqual(guide.revision(id), tonight)
        now += 25 * 3600
        listed = listed.lowerBound...now
        guide.listReadAgain()
        XCTAssertGreaterThan(guide.revision(id), tonight)
        XCTAssertEqual(guide.event(id)?.stage(at: now), .unplaced)
    }

    /// The day a name was first listed is kept while it stays the same, here
    /// and on the disk, so yesterday's isn't taken for tonight's.
    func testANameWithNoDayKeepsTheDayItCame() throws {
        func list(_ names: [String], _ day: Double, after before: LivePlaylistContents? = nil) -> LivePlaylistContents {
            LivePlaylistContents(groups: [], channels: names.enumerated().map { XtreamChannel(id: $0.offset, name: $0.element, groupID: nil, logoURL: nil, hasGuide: true, guideID: nil) },
                                 playlistID: "p", login: .init(server: URL(string: "http://a")!, username: "a", password: "b"), readAt: now + day * 86_400, after: before)
        }
        let names = ["LIVE EVENT 01 - 8pm Slam", "LIVE EVENT 02 - 7pm Brawl", "News", "LIVE GAME 01 - 8pm Slam", "Match 02 - 8pm Slam"]
        let first = list(names, 0), second = list(names, 1, after: first)
        let back = try XCTUnwrap(LivePlaylistContents(LiveDiskCache.unpack(LivePlaylistContents.Saved.self, LiveDiskCache.pack(second.saved)), playlistID: "p"))
        let third = list(["LIVE EVENT 01 - 8pm Slam", "LIVE EVENT 02 - 9pm Rumble", "News"] + names.suffix(2), 2, after: back)
        XCTAssertEqual([0, 1, 2].map(first.namedAt), [now, now, now])
        XCTAssertEqual([0, 1].map(back.namedAt), [now, now])
        XCTAssertEqual([0, 1].map(third.namedAt), [now, now + 2 * 86_400])
        XCTAssertEqual(third.namedAt(2), third.readAt, "Only names that could need it are kept")
        // Every channel whose time can be a day's keeps it.
        for id in 3...4 {
            XCTAssertEqual(third.namedAt(id), now)
            XCTAssertNotNil(LiveEventReader(now: now, listed: now).read(names[id])?.start)
        }
    }

    /// An answer with nothing in it, while a guide kept from before is still
    /// being opened, is an answer once that guide has nothing either.
    func testAnEmptyAnswerWhileAGuideOpensIsAnAnswer() async throws {
        var isOpening = true, asked = 0
        let channel = LiveBroadcast(playlistID: "p", streamID: 1, name: "Channel 1")
        let guide = LivePlaylistGuide(source: .init(
            channel: { $0 == channel.id ? channel : nil }, hasGuide: { _ in true }, read: { _ in
                asked += 1
                return []
            }, isOn: { true }, now: { [weak self] in self?.now ?? Date() }, isOpening: { _ in isOpening }
        ), settle: .milliseconds(10))
        guide.show([channel.id])
        try await wait("the answer") { asked == 1 && guide.load.reading == 0 }
        XCTAssertEqual(guide.knowledge(channel.id), .unread)
        isOpening = false
        guide.guidesChanged()
        XCTAssertEqual(guide.knowledge(channel.id), .read)
        guide.stop()
    }

    /// A whole guide that comes late and begins later has nothing to say of
    /// what the service said is on now.
    func testALateGuideLeavesWhatIsOnNow() async throws {
        var version = 0
        let channel = LiveBroadcast(playlistID: "p", streamID: 1, name: "Channel 1"), later = listing(300, 60, "Later")
        let guide = LivePlaylistGuide(source: .init(
            channel: { $0 == channel.id ? channel : nil }, hasGuide: { _ in true }, read: { [self] _ in [listing(-10, 70, "On now")] },
            isOn: { true }, now: { [weak self] in self?.now ?? Date() }, version: { $1 == .own ? version : 0 },
            brief: { _, kind, _ in kind == .own ? [later] : [] }, listings: { _, kind in kind == .own ? [later] : [] }
        ), settle: .milliseconds(10))
        guide.show([channel.id])
        try await wait("the answer") { guide.programme(channel.id, at: self.now)?.title.title == "On now" }
        version = 1
        guide.guidesChanged()
        XCTAssertEqual(guide.programme(channel.id, at: now)?.title.title, "On now")
        XCTAssertEqual(guide.programme(channel.id, at: now + 301 * 60)?.title.title, "Later")
        guide.stop()
    }

    func testOnlyRowsOnScreenAreAskedForAndNeverWhileMoving() async throws {
        var asked: [Int] = [], running = 0, most = 0
        let (guide, ids) = makeGuide { channel in
            asked.append(channel.streamID)
            running += 1
            most = max(most, running)
            defer { running -= 1 }
            try await Task.sleep(for: .milliseconds(10))
            return [self.listing(-10, 300, "On \(channel.streamID)")]
        }
        guide.show(Array(ids[0..<8]), isMoving: true)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(asked, [])
        XCTAssertEqual(guide.programme(ids[0], at: now)?.isFiller, true)
        let revision = guide.revision(ids[0])
        guide.show(Array(ids[0..<8]))
        try await wait("every row") { asked.count == 7 && guide.load.reading == 0 }
        XCTAssertEqual(Set(asked), [1, 2, 3, 4, 6, 7, 8], "The fifth has no guide")
        XCTAssertEqual(guide.knowledge(ids[4]), .read)
        XCTAssertEqual(most, LivePlaylistGuide.atOnce)
        XCTAssertGreaterThan(guide.revision(ids[0]), revision)
        XCTAssertEqual(guide.programme(ids[0], at: now)?.title.title, "On 1")
        XCTAssertEqual(guide.programme(ids[4], at: now)?.title.title, "Channel 5")
        // Shown again, they're known.
        guide.show(Array(ids[0..<8]))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(asked.count, 7)
        // Asked for again as it runs out.
        now += 4 * 3600
        guide.show([ids[0]])
        try await wait("the next reading") { asked.count == 8 && guide.load.reading == 0 }
        guide.stop()
    }

    func testRowsThatScrollAwayAreDropped() async throws {
        var asked: [Int] = []
        let (guide, ids) = makeGuide(600) { channel in
            asked.append(channel.streamID)
            try await Task.sleep(for: .seconds(channel.streamID <= 4 ? 30 : 0))
            return []
        }
        guide.show(Array(ids[0..<4]))
        try await wait("the first four") { asked.count == 4 }
        guide.show(Array(ids[10..<13]))
        XCTAssertEqual(guide.load.reading, 0, "What's left the screen is given up")
        try await wait("the rows on screen now") { asked.sorted() == [1, 2, 3, 4, 11, 12, 13] }
        for id in ids { _ = guide.programmes(id, from: now, to: now + 3600) }
        XCTAssertLessThanOrEqual(guide.load.rows, LivePlaylistGuide.rowsKept * 5 / 4)
        guide.stop()
    }

    func testAServiceThatTurnsAwayIsLeftAlone() async throws {
        var asked = 0
        let (guide, ids) = makeGuide { _ in
            asked += 1
            throw XtreamClient.Failure.refused
        }
        guide.show(Array(ids[0..<4]))
        try await wait("the first refusals") { asked > 0 && guide.load.reading == 0 }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertLessThanOrEqual(asked, LivePlaylistGuide.atOnce + 1)
        let before = asked
        guide.show(Array(ids[0..<4]))
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(asked, before)
        now += 31
        guide.show(Array(ids[0..<4]))
        try await wait("another go") { asked > before }
        guide.stop()
    }

    // MARK: What leaves the app, and what stays on it

    /// Adding, browsing and watching the guide go by asks for four things.
    func testNothingButLiveIsEverAskedFor() async throws {
        let store = makeStore()
        _ = try await store.check(Self.form)
        let playlist = try await store.add(Self.form)
        store.sidebarOpened()
        store.choose(.group(playlistID: playlist.id, groupID: "4"))
        await store.refresh(playlist.id)
        _ = await store.search("harbour")
        let ids = store.broadcasts(in: .playlist(id: playlist.id)).map(\.id)
        store.guide.show(ids)
        try await wait("the guide") { store.guide.programme(ids[0], at: self.now)?.title.title == "Tides Tonight" }
        try await wait("every row") { store.guide.load.reading == 0 }
        _ = await store.streams(for: store.broadcasts(in: .playlist(id: playlist.id))[0])
        store.guide.stop()

        let actions = service.requests.map { url in
            URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "action" }?.value ?? "sign-in"
        }
        XCTAssertEqual(Set(actions), ["sign-in", "get_live_categories", "get_live_streams", "get_short_epg"])
        XCTAssertEqual(Set(service.requests.map(\.path)), ["/player_api.php"])
        XCTAssertTrue(service.requests.allSatisfy(XtreamClient.isAllowed))
        XCTAssertEqual(service.headers, ["Accept", "User-Agent"], "No media server's sign-in goes with it")
    }

    /// Every file, setting and line of the log, searched for the login.
    func testThePasswordIsKeptNowhereElse() async throws {
        let began = Date()
        service.channels[0]["stream_icon"] = "http://tv.example:8080/live/harbour/\(XtreamClient.encoded(Self.password))/1.png"
        let store = makeStore(), playlist = try await store.add(Self.form)
        let channel = try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first)
        XCTAssertNil(channel.logoURL)
        store.setFavourite(channel.id, true)
        let streams = await store.streams(for: channel)
        XCTAssertEqual(streams.map(\.pathExtension), ["ts", "m3u8"])
        service.isDown = true
        await store.refresh(playlist.id)
        service.isDown = false
        service.password = "changed"
        await store.refresh(playlist.id)
        try await wait("the saved list") { !self.savedFiles().isEmpty }

        let secrets = [Self.password, XtreamClient.encoded(Self.password), "tide-4417"]
        var texts = [String(decoding: try XCTUnwrap(saved[scope!]), as: UTF8.self)]
        for file in savedFiles() {
            let data = try Data(contentsOf: file)
            texts.append(String(decoding: data, as: UTF8.self))
            texts.append(String(decoding: try (data as NSData).decompressed(using: .lzfse) as Data, as: UTF8.self))
        }
        XCTAssertTrue(texts.contains { $0.contains("Harbour One") }, "The search has to be able to read them")
        texts.append("\(UserDefaults.standard.dictionaryRepresentation())")
        texts.append("\(SharedStorage.suite.dictionaryRepresentation())")
        // The log is asked for one word of the password, and has to find the
        // line written here to show that it can.
        Logger(subsystem: "tests", category: "playlists").notice("tide-line")
        let log = try OSLogStore(scope: .currentProcessIdentifier)
        let lines = try log.getEntries(at: log.position(date: began), matching: NSPredicate(format: "composedMessage CONTAINS 'tide-'"))
        XCTAssertEqual(lines.map(\.composedMessage), ["tide-line"])
        for text in texts {
            for secret in secrets { XCTAssertFalse(text.contains(secret), "The password is in: \(text.prefix(200))") }
        }
    }

    /// The device's own Keychain and settings, under names nothing else uses.
    func testTheRealKeychainAndSettings() throws {
        let live = LivePlaylistEnvironment.live, id = "test-" + UUID().uuidString
        let owner = LiveScope(server: id, profile: "p")
        XCTAssertNil(try live.password(id))
        XCTAssertTrue(live.savePassword(Self.password, id))
        XCTAssertEqual(try live.password(id), Self.password)
        live.save(Data("{}".utf8), owner)
        XCTAssertEqual(live.load(owner), Data("{}".utf8))
        XCTAssertNil(SharedStorage.suite.data(forKey: LivePlaylistEnvironment.key(owner)), "The widgets have no use for it")
        live.removePassword(id)
        live.save(nil, owner)
        XCTAssertNil(try live.password(id))
        XCTAssertNil(live.load(owner))
    }

    private func savedFiles() -> [URL] {
        let files = (try? FileManager.default.subpathsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.contains("channels-v1") }.map { folder.appendingPathComponent($0) }
    }
}

/// Keeps a stand-in's answers back until it's opened, and says when the first
/// was asked for.
private final class HeldAnswers: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOpen = false, arrived = 0

    var hasArrived: Bool {
        condition.lock()
        defer { condition.unlock() }
        return arrived > 0
    }

    func wait() {
        condition.lock()
        arrived += 1
        while !isOpen { condition.wait() }
        condition.unlock()
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }
}

/// An Xtream service in memory, which keeps every address it was asked for.
final class StandInXtream: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [URL] = []
    /// Gives the whole guide. Most services in these tests have none.
    var whole: StandInGuides?
    /// Each channel's own guide, when it isn't the usual one.
    var guide: String?
    /// Turns away a request that comes while it's answering another.
    var takesOne = false
    private var answering = 0
    private var crowded = 0
    /// How many it has turned away for that.
    var turnedAway: Int { lock.withLock { crowded } }
    var isCrowded: Bool { lock.withLock { answering > 1 } }
    private var sent = Set<String>()
    var password: String
    /// Its sign-in reply, when it isn't the usual one.
    var account: String?
    var isDown = false
    var refusedScheme: String?
    /// Its sign-in answers, and its lists don't.
    var failsLists = false
    /// Turns its categories away, and nothing else.
    var refusesGroups = false
    /// Its categories, when they aren't the usual ones.
    var groups: String?
    /// The next answers' statuses.
    var statuses: [Int] = []
    var beforeAnswer: (@Sendable () -> Void)?
    var channels: [[String: Any]] = [
        ["stream_id": 1, "name": "Harbour One", "category_id": "2", "epg_channel_id": "one"],
        ["stream_id": "2", "name": "Harbour Two", "category_id": 2],
        ["stream_id": 3, "name": "## X ##", "category_id": "2"],
        ["stream_id": 4, "name": "Lantern", "category_id": "3", "epg_channel_id": NSNull()],
        ["stream_id": 5, "name": "Tide", "category_id": "4"],
        ["stream_id": 6, "name": "Gull", "category_id": "4"],
    ]

    init(password: String = "tide-4417") { self.password = password }

    var requests: [URL] { lock.withLock { asked } }
    var headers: Set<String> { lock.withLock { sent } }
    func clear() { lock.withLock { asked = [] } }

    var client: XtreamClient {
        XtreamClient(send: { [weak self] request in
            guard let self else { throw URLError(.cancelled) }
            return try answer(request)
        }, wait: { _ in }, download: whole?.downloader)
    }

    private func answer(_ request: URLRequest) throws -> (Data, Int) {
        guard let url = request.url else { throw URLError(.badURL) }
        let isCrowded = lock.withLock {
            answering += 1
            if takesOne, answering > 1 { crowded += 1 }
            return takesOne && answering > 1
        }
        defer { lock.withLock { answering -= 1 } }
        beforeAnswer?()
        return try lock.withLock {
            if isCrowded {
                asked.append(url)
                return (Data(), 429)
            }
            asked.append(url)
            sent.formUnion(request.allHTTPHeaderFields?.keys.map { $0 } ?? [])
            if isDown || url.scheme == refusedScheme { throw URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: url]) }
            if failsLists, url.query()?.contains("action=") == true { throw URLError(.serverCertificateUntrusted) }
            if !statuses.isEmpty { return (Data(), statuses.removeFirst()) }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems ?? []
            func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
            guard value("password") == password else { return (Data(#"{"user_info":{"auth":0}}"#.utf8), 200) }
            switch value("action") {
            case nil:
                let usual = #"{"user_info":{"auth":1,"status":"Active","exp_date":"1900000000","max_connections":"1","allowed_output_formats":["m3u8","ts"]}}"#
                return (Data((account ?? usual).utf8), 200)
            case "get_live_categories" where refusesGroups:
                return (Data(), 403)
            case "get_live_categories":
                if let groups { return (Data(groups.utf8), 200) }
                return (Data(####"[{"category_id":"1","category_name":"### NEWS ###"},{"category_id":2,"category_name":"UK| Sport"},{"category_id":"3","category_name":"Docks"},{"category_id":"4","category_name":"UK| Sport"}]"####.utf8), 200)
            case "get_live_streams":
                return (try JSONSerialization.data(withJSONObject: channels), 200)
            case "get_short_epg":
                if let guide { return (Data(guide.utf8), 200) }
                let title = Data("Tides Tonight".utf8).base64EncodedString()
                return (Data(#"{"epg_listings":[{"title":"\#(title)","start_timestamp":"1799999000","stop_timestamp":"1800009000"}]}"#.utf8), 200)
            default:
                return (Data("[]".utf8), 200)
            }
        }
    }
}
