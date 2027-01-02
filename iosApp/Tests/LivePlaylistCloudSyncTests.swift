import CloudKit
import OSLog
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Two of a person's devices keeping Live's playlists and favourites in step
/// through one iCloud record, which is kept in memory here. No real iCloud is
/// used, and on a simulator the app itself has none to use.
@MainActor
final class LivePlaylistCloudSyncTests: XCTestCase {
    private typealias Synced = SyncedPlaylists

    /// The record, with iCloud's rule that a save needs the latest copy.
    @MainActor private final class FakeCloud {
        var payload: Data?
        var version = 0, reads = 0, saves = 0
        var user = "someone"
        var failsToRead = false, failsToSave = false
        /// Runs once, as another device would, before the next save.
        var beforeSave: (() -> Void)?
        /// Runs once while a read is on its way.
        var duringRead: (() -> Void)?

        var cloud: LivePlaylistCloudSync.Cloud {
            .init(user: { [self] in user }, read: { [self] in
                reads += 1
                if failsToRead { throw CKError(.networkFailure) }
                let copy = CKRecord(recordType: "Test")
                copy["version"] = version as NSNumber
                let payload = payload
                await Task.yield()
                duringRead?()
                duringRead = nil
                return (payload, copy)
            }, save: { [self] data, copy in
                beforeSave?()
                beforeSave = nil
                if failsToSave { throw CKError(.quotaExceeded) }
                guard copy["version"] as? Int == version else { return false }
                saves += 1
                version += 1
                payload = data
                return true
            })
        }

        var record: LivePlaylistsRecord {
            get throws { try payload.map { try JSONDecoder().decode(LivePlaylistsRecord.self, from: $0) } ?? LivePlaylistsRecord() }
        }
    }

    /// One of a person's devices, with its own settings, Keychain and clock.
    @MainActor private final class Device {
        let name: String
        let defaults: UserDefaults
        let folder: URL
        var keychain: [String: String] = [:]
        var refusesKeychain = false
        var locksKeychain = false
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var scope: LiveScope?
        var accounts: [TVSavedAccount]
        var isBusy = false, isLiveOn = true
        /// How long a change waits to be sent. Used from the next launch.
        var settle = Duration.seconds(600)
        var playing: String?
        /// How often an open Live looks. Used from the next launch.
        var looksEvery = Duration.seconds(60)
        /// Runs as the store looks up whose playlists it has.
        var asked: (() -> Void)?
        var library: [LiveChannel] = []
        private(set) var store: LivePlaylistStore!
        private(set) var sync: LivePlaylistCloudSync!
        private let cloud: FakeCloud
        private let services: [String: StandInXtream]
        let guides: StandInGuides

        init(_ name: String, _ cloud: FakeCloud, _ account: TVSavedAccount, _ defaults: UserDefaults, _ folder: URL, _ services: [String: StandInXtream]) {
            self.name = name
            self.cloud = cloud
            self.defaults = defaults
            self.folder = folder
            self.services = services
            accounts = [account]
            scope = LiveScope(server: account.serverID, profile: "profile")
            guides = StandInGuides(folder)
            relaunch()
        }

        /// Starts again with only what's on disk and in the Keychain.
        func relaunch() {
            store = LivePlaylistStore(environment: environment)
            sync = LivePlaylistCloudSync(
                cloud: cloud.cloud, defaults: defaults, store: { [weak self] in self!.store }, accounts: { [weak self] in self?.accounts ?? [] },
                isBusy: { [weak self] in self?.isBusy ?? true }, isLiveOn: { [weak self] in self?.isLiveOn ?? false },
                hasPlaylists: { [defaults] in defaults.object(forKey: LivePlaylistEnvironment.key($0)) != nil }, now: { [weak self] in self?.now ?? Date() },
                settle: settle, spacing: .zero, idleSpacing: .zero, retry: 0.03, longestWait: 0.1
            )
        }

        var files: [String] {
            ((try? FileManager.default.subpathsOfDirectory(atPath: folder.appendingPathComponent("lists").path)) ?? []).filter { $0.contains("-v") }
        }

        var environment: LivePlaylistEnvironment {
            let services = services
            return LivePlaylistEnvironment(
                scope: { [weak self] in
                    self?.asked?()
                    return self?.scope
                }, isOn: { [weak self] in self?.isLiveOn ?? false }, now: { [weak self] in self?.now ?? Date() },
                client: XtreamClient(send: { request in
                    guard let service = services[request.url?.host() ?? ""] else { throw URLError(.cannotFindHost) }
                    return try await service.client.send(request)
                }, wait: { _ in }),
                disk: LivePlaylistDiskCache(folder: folder.appendingPathComponent("lists")),
                load: { [defaults] in defaults.data(forKey: LivePlaylistEnvironment.key($0)) },
                save: { [defaults] in defaults.set($0, forKey: LivePlaylistEnvironment.key($1)) },
                password: { [weak self] id in
                    if self?.locksKeychain == true { throw KeychainReadFailure(status: errSecInteractionNotAllowed) }
                    return self?.keychain[id]
                },
                savePassword: { [weak self] password, id in
                    guard let self, !refusesKeychain else { return false }
                    keychain[id] = password
                    return true
                },
                removePassword: { [weak self] in self?.keychain[$0] = nil }, library: { [weak self] in self?.library ?? [] },
                guides: guides.downloader, guidePatience: .milliseconds(10),
                playing: { [weak self] in self?.playing }, edited: { [weak self] in self?.sync.playlistsChanged() },
                watched: { [weak self] in self?.sync.look() }, watchedEvery: looksEvery
            )
        }

        /// The saved profiles sync, and the playlists after them.
        func synchronize(removals: [String: Date] = [:], own: [String: Date] = [:]) async {
            sync.accountsSynchronized(removals: removals, own: own)
            await sync.running?.value
        }

        @discardableResult
        func add(_ host: String = "tv.example", _ username: String = "harbour", name: String = "") async throws -> String {
            try await store.add(.init(address: "http://" + host, username: username, password: "tide-4417"), name: name).id
        }

        var names: [String] { store.playlists.map(\.name) }
        var favourites: [String] { store.favourites.map(\.name) }
        func password(_ id: String) -> String? { keychain[id] }
        /// The device's own ID for a playlist, by its address.
        func id(_ host: String = "tv.example") -> String? { store.playlists.first { $0.server.host() == host }?.id }
        func favourite(_ stream: Int, _ isFavourite: Bool = true, on host: String = "tv.example") {
            store.setFavourite("broadcast.\(id(host) ?? "").\(stream)", isFavourite)
        }
    }

    private var services: [String: StandInXtream] = [:]

    private func suite() throws -> UserDefaults {
        let name = "vivid-playlists-cloud-" + UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private static func account(_ server: String, id: String = "account", user: String = "user") -> TVSavedAccount {
        TVSavedAccount(id: id, serverID: server, userID: user, username: "viewer",
                       profile: UserProfile(id: "profile", name: "viewer", avatarEmoji: nil, hasPin: false, isChild: false, isPrimary: true),
                       requiresLogin: false)
    }

    private func device(_ name: String, _ cloud: FakeCloud, server: String) throws -> Device {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LivePlaylistCloudSyncTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        if services.isEmpty {
            for host in ["tv.example", "other.example", "third.example"] { services[host] = StandInXtream() }
        }
        return Device(name, cloud, Self.account(server), try suite(), folder, services)
    }

    private func devices() throws -> (Device, Device, FakeCloud) {
        let server = "server-" + UUID().uuidString, cloud = FakeCloud()
        return (try device("phone", cloud, server: server), try device("tv", cloud, server: server), cloud)
    }

    private func identity(_ device: Device) -> String { VividCloudAccountIdentity.key(for: device.accounts[0]) }

    private func until(line: UInt = #line, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "timed out", line: line)
    }

    private func inStep(_ devices: Device..., times: Int = 2) async {
        for _ in 0..<times { for device in devices { await device.synchronize() } }
    }

    // MARK: In step

    /// Everything about a playlist, one way and then the other, and then
    /// silence.
    func testAPlaylistAndEverythingAboutItReachesTheOtherDevice() async throws {
        let (phone, tv, cloud) = try devices()
        let id = try await phone.add(name: "Mine")
        phone.store.setSort(.name, of: id)
        phone.store.setRefreshInterval(.sixHours, of: id)
        phone.guides.answer = Self.guide
        try await phone.store.addExternalGuide("http://epg.example/guide?key=tide-9", to: id)
        for stream in [1, 5, 4] { phone.favourite(stream) }
        phone.store.moveFavourite("broadcast.\(id).4", to: 0)
        await phone.synchronize()
        await tv.synchronize()

        let there = try XCTUnwrap(tv.store.playlists.first)
        XCTAssertEqual(tv.names, ["Mine"])
        XCTAssertEqual(there.server, phone.store.playlists[0].server)
        XCTAssertEqual(there.username, "harbour")
        XCTAssertEqual(tv.password(there.id), "tide-4417")
        XCTAssertEqual(tv.store.sort(of: there.id), .name)
        XCTAssertEqual(tv.store.refreshInterval(of: there.id), .sixHours)
        XCTAssertEqual(tv.password(LivePlaylistEnvironment.guideSecret(there.id)), "http://epg.example/guide?key=tide-9")
        XCTAssertEqual(tv.store.externalGuide(of: there.id)?.readAt, .distantPast, "It hasn't been read here yet")
        XCTAssertEqual(tv.store.externalGuide(of: there.id)?.isRefreshing, false, "Nor is it being read")
        XCTAssertEqual(tv.favourites, ["Lantern", "Harbour One", "Tide"])
        XCTAssertEqual(tv.store.favourites.map(\.id).first, "broadcast.\(there.id).4")

        // Its lists are read here, not sent.
        XCTAssertEqual(tv.store.broadcasts(in: .playlist(id: there.id)), [])
        tv.guides.answer = Self.guide
        tv.store.pageAppeared()
        try await until { tv.store.broadcasts(in: .playlist(id: there.id)).count == 6 && tv.store.externalGuide(of: there.id)?.summary.matched == 1 }
        try await until { tv.store.refreshState(of: there.id)?.running == nil }
        tv.store.pageDisappeared()

        let saves = cloud.saves
        await inStep(phone, tv, times: 3)
        XCTAssertEqual(cloud.saves, saves, "nothing changed, so nothing is sent")

        // And back.
        tv.store.rename(there.id, to: "Ours")
        tv.store.setSort(.playlist, of: there.id)
        tv.store.setRefreshInterval(.day, of: there.id)
        tv.store.removeExternalGuide(from: there.id)
        tv.favourite(1, false)
        tv.favourite(6)
        tv.store.setFavouriteSort(.added)
        await inStep(tv, phone)
        XCTAssertEqual(phone.names, ["Ours"])
        XCTAssertEqual(phone.store.playlists[0].id, id)
        XCTAssertEqual(phone.store.sort(of: id), .playlist)
        XCTAssertEqual(phone.store.refreshInterval(of: id), .day)
        XCTAssertNil(phone.store.externalGuide(of: id))
        XCTAssertNil(phone.password(LivePlaylistEnvironment.guideSecret(id)))
        XCTAssertEqual(phone.store.favouriteSort, .added)
        XCTAssertEqual(Set(phone.favourites), ["Lantern", "Tide", "Gull"])
        phone.relaunch()
        XCTAssertEqual(phone.names, ["Ours"])
    }

    /// A device with Live open takes what another one hides, without being
    /// left and opened again.
    func testAnOpenLiveTakesWhatAnotherDeviceHides() async throws {
        let (phone, tv, cloud) = try devices()
        let id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.store.pageAppeared()
        try await until { tv.store.broadcasts(in: .playlist(id: there)).count == 6 }
        try await until { tv.sync.running == nil }
        XCTAssertNotNil(phone.store.hideChannel("broadcast.\(id).4"))
        await phone.synchronize()
        XCTAssertEqual(tv.store.hiddenChannelCount(in: there), 0)

        // As Live opens.
        tv.store.pageDisappeared()
        tv.store.pageAppeared()
        try await until { tv.store.hiddenChannels(in: there).map(\.name) == ["Lantern"] }
        XCTAssertEqual(tv.store.broadcasts(in: .playlist(id: there)).count, 5)

        // And once a minute while it stays open.
        tv.store.pageDisappeared()
        tv.looksEvery = .milliseconds(30)
        tv.relaunch()
        await tv.synchronize()
        tv.store.pageAppeared()
        try await until { tv.sync.running == nil }
        XCTAssertNotNil(phone.store.hideChannel("broadcast.\(id).1"))
        await phone.synchronize()
        try await until { tv.store.hiddenChannelCount(in: there) == 2 }

        // But never before the saved profiles have synced.
        tv.store.pageDisappeared()
        tv.looksEvery = .seconds(60)
        tv.relaunch()
        let reads = cloud.reads
        tv.store.pageAppeared()
        XCTAssertNil(tv.sync.running)
        await tv.synchronize()
        XCTAssertEqual(cloud.reads, reads + 1)
        tv.store.pageDisappeared()
    }

    /// A change that's still waiting goes up as Vivid is left, and the system
    /// is asked for the time only when there's something to finish.
    func testWhatWasJustChangedGoesUpAsVividIsLeft() async throws {
        let (phone, tv, cloud) = try devices()
        let id = try await phone.add()
        await inStep(phone, tv)
        var asked = 0, ended = 0
        func leave() { phone.sync.finishBeforeLeaving { _ in asked += 1; return { ended += 1 } } }
        leave()
        XCTAssertEqual(asked, 0, "it has gone up already")
        XCTAssertNotNil(phone.store.hideChannel("broadcast.\(id).4"))
        leave()
        XCTAssertEqual(asked, 1)
        try await until { ended == 1 }
        await tv.synchronize()
        XCTAssertEqual(tv.store.hiddenChannelCount(in: try XCTUnwrap(tv.id())), 1)

        // Just opened, with the saved profiles still to sync: it goes up behind
        // them, in the same time.
        phone.settle = .milliseconds(10)
        phone.relaunch()
        phone.store.rename(id, to: "Later")
        try await Task.sleep(for: .milliseconds(60))
        leave()
        XCTAssertEqual(asked, 2)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(ended, 1, "not until it's there")
        await phone.synchronize()
        try await until { ended == 2 }
        await tv.synchronize()
        XCTAssertEqual(tv.names, ["Later"])

        // One that fails on the way out is tried again if Vivid comes back.
        cloud.failsToRead = true
        phone.store.rename(id, to: "Last")
        leave()
        try await until { ended == 3 }
        cloud.failsToRead = false
        try await until { phone.sync.pending != nil && phone.sync.running == nil }
        try await Task.sleep(for: .milliseconds(60))
        await phone.sync.running?.value
        await tv.synchronize()
        XCTAssertEqual(tv.names, ["Last"])
    }

    private static let guide = Data("""
    <tv><channel id="one"><display-name>One</display-name></channel>
    <programme start="20270115070000 +0000" stop="20270118070000 +0000" channel="one"><title>Long</title></programme>
    <programme start="20270115070000 +0000" stop="20270116070000 +0000" channel="one"><title>On</title></programme></tv>
    """.utf8)

    /// Playlists from before there was any of this go up by themselves.
    func testWhatWasHereBeforeGoesUpTheFirstTime() async throws {
        let (phone, tv, cloud) = try devices(), scope = try XCTUnwrap(phone.scope)
        let old = #"{"entries":[{"formats":["ts"],"playlist":{"id":"old-1","name":"Mine","server":"http://tv.example","username":"harbour"},"sort":"name"}],"favourites":[{"id":"broadcast.old-1.4","broadcast":{"playlistID":"old-1","streamID":4,"name":"Lantern"}},{"id":"series.s1"}]}"#
        phone.defaults.set(Data(old.utf8), forKey: LivePlaylistEnvironment.key(scope))
        phone.keychain["old-1"] = "tide-4417"
        let own = LiveChannel(source: .series(id: "s1"), sourceName: "Own", seed: 1, anchor: phone.now)
        let isOwn = own.id
        phone.defaults.set(Data(old.replacingOccurrences(of: "series.s1", with: isOwn).utf8), forKey: LivePlaylistEnvironment.key(scope))
        phone.relaunch()
        await phone.synchronize()
        XCTAssertEqual(cloud.saves, 1)
        await tv.synchronize()
        tv.library = [own]
        XCTAssertEqual(tv.names, ["Mine"])
        XCTAssertEqual(tv.store.sort(of: tv.store.playlists[0].id), .name)
        XCTAssertEqual(tv.favourites, ["Lantern", "Own"], "Both kinds of channel")
        XCTAssertEqual(phone.store.playlists.map(\.id), ["old-1"], "It's still the same one here")
        await inStep(phone, tv)
        XCTAssertEqual(cloud.saves, 1)
        // Any change made since beats it.
        tv.store.rename(try XCTUnwrap(tv.id()), to: "Renamed")
        await inStep(tv, phone)
        XCTAssertEqual(phone.names, ["Renamed"])
    }

    /// The same account added on both before they've met is one playlist, and
    /// the favourites of each go with it.
    func testTheSamePlaylistAddedTwiceIsOne() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add(name: "Phone's")
        phone.favourite(1)
        phone.favourite(5)
        tv.now += 60
        try await tv.add(name: "TV's")
        tv.favourite(4)
        tv.favourite(5)
        await inStep(phone, tv)
        for device in [phone, tv] {
            XCTAssertEqual(device.names, ["TV's"], device.name)
            XCTAssertEqual(Set(device.favourites), ["Harbour One", "Tide", "Lantern"], device.name)
            XCTAssertEqual(device.keychain.count, 1)
        }
        XCTAssertEqual(phone.favourites, tv.favourites)
    }

    /// Two that become the same account later are joined, on every device.
    func testTwoThatBecomeTheSameAccountAreJoined() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add("tv.example")
        try await phone.add("other.example", name: "Other")
        phone.favourite(1, on: "tv.example")
        phone.favourite(4, on: "other.example")
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 2)
        // The service moved to the other's address.
        tv.now += 60
        try await tv.store.signIn(try XCTUnwrap(tv.id("other.example")), .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        await inStep(tv, phone, times: 3)
        for device in [phone, tv] {
            XCTAssertEqual(device.store.playlists.map { $0.server.host() }, ["tv.example"], device.name)
            XCTAssertEqual(Set(device.favourites), ["Harbour One", "Lantern"], device.name)
            XCTAssertEqual(device.keychain.count, 1, device.name)
        }
        // Removed on one, it's gone from both.
        phone.now += 120
        phone.store.remove(try XCTUnwrap(phone.id()))
        await inStep(phone, tv)
        XCTAssertEqual(tv.names, [])
    }

    func testJoiningKeepsTheOneThatsPlaying() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add("tv.example")
        try await phone.add("other.example")
        await inStep(phone, tv)
        let playing = try XCTUnwrap(phone.id("other.example"))
        phone.playing = playing
        tv.now += 60
        try await tv.store.signIn(try XCTUnwrap(tv.id("other.example")), .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        await inStep(tv, phone, times: 3)
        XCTAssertEqual(phone.store.playlists.map(\.id), [playing])
        XCTAssertEqual(tv.store.playlists.count, 1)
        XCTAssertEqual(phone.password(playing), "tide-4417")
    }

    func testPlaylistsAddedOnTwoDevicesAtOnceAreBothKept() async throws {
        let (phone, tv, cloud) = try devices()
        try await phone.add("tv.example", name: "One")
        try await tv.add("other.example", name: "Two")
        // The TV saves while the phone is about to.
        cloud.beforeSave = {
            let theirs = Synced(playlists: ["third": .init(login: .init(value: .init(server: "http://third.example", username: "a", password: "b"), at: 5),
                                                           name: .init(value: "Three", at: 5))])
            let name = LivePlaylistsRecord.name(server: phone.accounts[0].serverID, profile: "profile")
            cloud.payload = try? JSONEncoder().encode(LivePlaylistsRecord(entries: [name: .playlists(theirs)]))
            cloud.version += 1
        }
        await phone.synchronize()
        await inStep(tv, phone)
        XCTAssertEqual(Set(phone.names), ["One", "Two", "Three"])
        XCTAssertEqual(Set(tv.names), ["One", "Two", "Three"])
    }

    // MARK: Signing in again and removing

    func testANewPasswordReplacesTheOldOneAndKeepsTheFavourites() async throws {
        let (phone, tv, _) = try devices()
        let id = try await phone.add()
        phone.favourite(1)
        await inStep(phone, tv)
        services["tv.example"]?.password = "tide-new"
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://tv.example", username: "harbour", password: "tide-new"))
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        XCTAssertEqual(tv.password(there), "tide-new")
        XCTAssertEqual(tv.favourites, ["Harbour One"])
        // Moved to another address, it's still the same playlist.
        tv.now += 120
        try await tv.store.signIn(there, .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
        phone.now += 180
        let before = phone.store.readAt(id)
        await inStep(tv, phone)
        XCTAssertEqual(phone.store.playlists.map(\.id), [id])
        XCTAssertEqual(phone.store.playlists[0].server.host(), "other.example")
        XCTAssertEqual(phone.password(id), "tide-4417")
        XCTAssertEqual(phone.favourites, ["Harbour One"])
        // Its channels are read again, which may have begun already.
        XCTAssertNotEqual(phone.store.readAt(id), before)
        for _ in 0..<500 where phone.store.readAt(id) != phone.now { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(phone.store.readAt(id), phone.now)
    }

    func testRemovingTakesItFromEveryDeviceForGood() async throws {
        let (phone, tv, cloud) = try devices()
        let id = try await phone.add()
        phone.favourite(1)
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.store.open(there)
        try await until { tv.store.status(of: there) == .ready }
        try await until { !tv.files.isEmpty }
        tv.store.choose(.playlist(id: there))
        // The TV renamed it while it was away, and doesn't know yet.
        tv.store.rename(there, to: "Renamed")
        phone.now += 60
        phone.store.remove(id)
        await inStep(phone, tv)
        XCTAssertEqual(tv.names, [])
        XCTAssertEqual(tv.keychain, [:])
        XCTAssertEqual(tv.favourites, [])
        XCTAssertEqual(tv.store.section, .library)
        try await until { tv.files.isEmpty }
        await inStep(tv, phone)
        XCTAssertEqual(phone.names, [])
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-"), "Its password went too")

        // Added again, it's back, without the favourites it had.
        phone.now += 60
        try await phone.add()
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 1)
        XCTAssertEqual(tv.favourites, [])
    }

    /// A clock that's behind doesn't lose a change made after another one.
    func testADeviceWhoseClockIsBehindStillCounts() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add()
        phone.favourite(1)
        await inStep(phone, tv)
        tv.now -= 30 * 24 * 3600
        tv.store.rename(try XCTUnwrap(tv.id()), to: "Later")
        tv.favourite(1, false)
        await inStep(tv, phone)
        XCTAssertEqual(phone.names, ["Later"])
        XCTAssertEqual(phone.favourites, [])
        tv.store.remove(try XCTUnwrap(tv.id()))
        await inStep(tv, phone)
        XCTAssertEqual(phone.names, [])
        try await tv.add(name: "Again")
        await inStep(tv, phone)
        XCTAssertEqual(phone.names, ["Again"])
    }

    /// One that's removed elsewhere plays on here until it's left.
    func testOneThatsPlayingIsRemovedOnceItIsLeft() async throws {
        let (phone, tv, cloud) = try devices()
        let id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.playing = there
        phone.now += 60
        phone.store.remove(id)
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 1)
        XCTAssertNotNil(tv.password(there))
        await inStep(phone, tv)
        XCTAssertEqual(phone.names, [], "It isn't put back meanwhile")
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-"))
        tv.playing = nil
        try await until { tv.names.isEmpty }
        XCTAssertEqual(tv.keychain, [:])
    }

    // MARK: The Keychain

    func testAPasswordTheKeychainRefusesIsTriedAgain() async throws {
        let (phone, tv, cloud) = try devices()
        let id = try await phone.add()
        phone.favourite(1)
        await phone.synchronize()
        tv.refusesKeychain = true
        await tv.synchronize()
        XCTAssertEqual(tv.names, [])
        await inStep(phone, tv)
        XCTAssertEqual(phone.store.playlists.map(\.id), [id], "It was never a removal")
        XCTAssertEqual(try cloud.record.entries.count, 1)
        tv.refusesKeychain = false
        try await until { tv.store.playlists.count == 1 }
        XCTAssertEqual(tv.favourites, ["Harbour One"])

        // The same for a new password, with the old one kept until then.
        services["tv.example"]?.password = "tide-new"
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://tv.example", username: "harbour", password: "tide-new"))
        tv.refusesKeychain = true
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        XCTAssertEqual(tv.password(there), "tide-4417")
        XCTAssertEqual(phone.password(id), "tide-new")
        tv.refusesKeychain = false
        try await until { tv.password(there) == "tide-new" }
    }

    /// A Keychain that can't be read says nothing about what's in it, and one
    /// that lost a password gets it back.
    func testAKeychainThatCantBeReadIsNoRemoval() async throws {
        let (phone, tv, _) = try devices()
        let id = try await phone.add()
        phone.locksKeychain = true
        await inStep(phone, tv)
        XCTAssertEqual(tv.names, [], "There's nothing to give yet")
        phone.locksKeychain = false
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 1)
        phone.locksKeychain = true
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 1)
        XCTAssertEqual(phone.store.playlists.map(\.id), [id])
        phone.locksKeychain = false
        phone.keychain = [:]
        await phone.synchronize()
        XCTAssertEqual(phone.password(id), "tide-4417")
    }

    /// While it can't be read, the record's older copy never takes the place of
    /// a newer one here, and a guide isn't started over.
    func testAKeychainThatCantBeReadKeepsWhatIsNewerHere() async throws {
        let (phone, tv, _) = try devices()
        let id = try await phone.add()
        phone.guides.answer = Self.guide
        try await phone.store.addExternalGuide("http://epg.example/one", to: id)
        await inStep(phone, tv)
        let summary = try XCTUnwrap(phone.store.externalGuide(of: id)?.summary)
        XCTAssertEqual(summary.matched, 1)

        services["tv.example"]?.password = "tide-new"
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://tv.example", username: "harbour", password: "tide-new"))
        phone.locksKeychain = true
        await inStep(phone, tv)
        XCTAssertEqual(phone.password(id), "tide-new")
        XCTAssertEqual(phone.store.externalGuide(of: id)?.summary, summary)
        // Signing in reads the guides again by itself. Nothing is left waiting
        // once that's done.
        for _ in 0..<200 where phone.store.externalGuide(of: id)?.isRefreshing == true { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(phone.store.externalGuide(of: id)?.isRefreshing, false)

        phone.locksKeychain = false
        await inStep(phone, tv)
        XCTAssertEqual(tv.password(try XCTUnwrap(tv.id())), "tide-new")
        XCTAssertEqual(phone.password(id), "tide-new")
        XCTAssertEqual(phone.store.externalGuide(of: id)?.summary, summary)
    }

    /// Its removal is still in the record, and nobody could be told yet that
    /// it's back.
    func testAPlaylistAddedAgainStaysWhileItsPasswordCantBeRead() async throws {
        let (phone, tv, _) = try devices(), first = try await phone.add()
        await inStep(phone, tv)
        phone.now += 60
        phone.store.remove(first)
        await inStep(phone, tv)
        XCTAssertEqual(tv.names, [])
        phone.now += 60
        let id = try await phone.add(name: "Back")
        phone.favourite(1)
        phone.locksKeychain = true
        await inStep(phone, tv)
        XCTAssertEqual(phone.store.playlists.map(\.id), [id])
        XCTAssertEqual(phone.password(id), "tide-4417")
        XCTAssertEqual(phone.favourites, ["Harbour One"])
        XCTAssertEqual(phone.store.broadcasts(in: .playlist(id: id)).count, 6)

        phone.locksKeychain = false
        await inStep(phone, tv)
        XCTAssertEqual(phone.store.playlists.map(\.id), [id])
        XCTAssertEqual(tv.names, ["Back"])
        XCTAssertEqual(tv.favourites, ["Harbour One"])
    }

    /// Two were joined elsewhere, but one has been signed in to another
    /// account here since, which can't be read to say so.
    func testJoiningWaitsForANewerPasswordThatCantBeRead() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add("tv.example")
        let other = try await phone.add("other.example")
        await inStep(phone, tv)
        tv.now += 60
        try await tv.store.signIn(try XCTUnwrap(tv.id("other.example")), .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        await tv.synchronize()
        phone.now += 120
        try await phone.store.signIn(other, .init(address: "http://third.example", username: "harbour", password: "tide-4417"))
        phone.locksKeychain = true
        await phone.synchronize()
        XCTAssertEqual(phone.password(other), "tide-4417")
        XCTAssertNotNil(phone.id("third.example"))
        phone.locksKeychain = false
        await inStep(phone, tv, times: 3)
        for device in [phone, tv] { XCTAssertEqual(device.store.playlists.map { $0.server.host() }, ["third.example"], device.name) }
    }

    /// The same for an external guide nobody else has heard of.
    func testJoiningWaitsForANewerGuideThatCantBeRead() async throws {
        let (phone, tv, _) = try devices(), address = "http://epg.example/guide?key=tide-9"
        try await phone.add("tv.example")
        let other = try await phone.add("other.example")
        await inStep(phone, tv)
        tv.now += 60
        try await tv.store.signIn(try XCTUnwrap(tv.id("other.example")), .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        await tv.synchronize()
        phone.now += 120
        phone.guides.answer = Self.guide
        try await phone.store.addExternalGuide(address, to: other)
        phone.locksKeychain = true
        await phone.synchronize()
        XCTAssertEqual(phone.password(LivePlaylistEnvironment.guideSecret(other)), address)
        phone.locksKeychain = false
        await inStep(phone, tv, times: 3)
        for device in [phone, tv] {
            XCTAssertEqual(device.store.playlists.count, 1, device.name)
            let id = try XCTUnwrap(device.id())
            XCTAssertEqual(device.password(LivePlaylistEnvironment.guideSecret(id)), address, device.name)
        }
    }

    // MARK: Added again, or for another account

    /// Another device moves the playlist to another account just as its old
    /// login is added here again. That password is never kept for the new one.
    func testAddingALoginThatIsMovedMeanwhile() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id()), scope = try XCTUnwrap(tv.scope)
        services["other.example"]?.password = "tide-other"
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://other.example", username: "harbour", password: "tide-other"))
        await phone.synchronize()
        let moved = try XCTUnwrap(try cloud.record.playlists(LivePlaylistsRecord.name(server: scope.server, profile: scope.profile)))

        let form = LivePlaylistForm(address: "http://tv.example", username: "harbour", password: "tide-4417")
        _ = try await tv.store.check(form)
        var asked = 0
        tv.asked = { [unowned tv] in
            asked += 1
            // First as it begins, and next with the list made and nothing saved.
            guard asked == 2 else { return }
            tv.asked = nil
            _ = tv.store.exchange(moved, in: scope, keepsEverything: false)
        }
        let added = try await tv.store.add(form, name: "Again")
        XCTAssertEqual(asked, 2)
        XCTAssertNotEqual(added.id, there)
        XCTAssertEqual(tv.password(there), "tide-other")
        XCTAssertEqual(tv.password(added.id), "tide-4417")
        XCTAssertEqual(tv.store.playlist(there)?.server.host(), "other.example")
        XCTAssertEqual(added.server.host(), "tv.example")
    }

    /// Marked by a device that hadn't heard the playlist was removed, a
    /// favourite goes with it, and isn't back when the playlist is.
    func testAFavouriteMarkedAfterTheRemovalGoesToo() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.store.open(there)
        try await until { tv.store.status(of: there) == .ready }
        phone.now += 60
        phone.store.remove(id)
        await phone.synchronize()
        tv.now += 120
        tv.favourite(1)
        XCTAssertEqual(tv.favourites, ["Harbour One"])
        await inStep(tv, phone)
        XCTAssertEqual(tv.favourites, [])
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("Harbour One"))
        phone.now += 180
        try await phone.add()
        phone.favourite(5)
        await inStep(phone, tv)
        for device in [phone, tv] { XCTAssertEqual(device.favourites, ["Tide"], device.name) }
    }

    /// A device that was away has what was chosen before the playlist was
    /// removed, which isn't how it came back.
    func testSettingsFromBeforeARemovalDontComeBack() async throws {
        let (phone, tv, _) = try devices(), first = try await phone.add()
        phone.store.setSort(.name, of: first)
        phone.store.setRefreshInterval(.sixHours, of: first)
        phone.guides.answer = Self.guide
        try await phone.store.addExternalGuide("http://epg.example/guide", to: first)
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        XCTAssertNotNil(tv.password(LivePlaylistEnvironment.guideSecret(there)))

        phone.now += 60
        phone.store.remove(first)
        phone.now += 60
        let id = try await phone.add()
        await inStep(phone, tv)
        for (device, id) in [(phone, id), (tv, there)] {
            XCTAssertEqual(device.store.playlists.map(\.id), [id], device.name)
            XCTAssertEqual(device.store.sort(of: id), .playlist, device.name)
            XCTAssertEqual(device.store.refreshInterval(of: id), .day, device.name)
            XCTAssertNil(device.store.externalGuide(of: id), device.name)
            XCTAssertNil(device.password(LivePlaylistEnvironment.guideSecret(id)), device.name)
        }
        // And what's chosen since is.
        phone.now += 60
        phone.store.setSort(.name, of: id)
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.sort(of: there), .name)
    }

    /// Another account's channel can have the same number, so nothing of the
    /// old one's plays or is shown with the new login.
    func testAnotherAccountElsewhereBringsItsOwnChannels() async throws {
        let (phone, tv, _) = try devices(), id = try await phone.add()
        phone.favourite(1)
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.store.open(there)
        try await until { tv.store.status(of: there) == .ready && tv.store.maxConnections(of: there) == 1 }
        let old = try XCTUnwrap(tv.store.broadcast("broadcast.\(there).1"))

        let service = try XCTUnwrap(services["other.example"])
        service.channels = [["stream_id": 1, "name": "Elsewhere One", "category_id": "2"]]
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
        service.isDown = true
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.broadcasts(in: .playlist(id: there)), [])
        XCTAssertNil(tv.store.maxConnections(of: there))
        try await until { tv.store.status(of: there) == .failed(.unreachable) }
        var streams = await tv.store.streams(for: old)
        XCTAssertEqual(streams, [], "Its number means nothing there yet")
        // Nor is the old list back after a relaunch.
        tv.relaunch()
        tv.store.open(there)
        try await until { tv.store.status(of: there) == .failed(.unreachable) }

        service.isDown = false
        streams = await tv.store.streams(for: old)
        XCTAssertEqual(streams, [], "It's another channel now")
        XCTAssertEqual(tv.favourites, ["Elsewhere One"])
        let new = try XCTUnwrap(tv.store.broadcast("broadcast.\(there).1"))
        streams = await tv.store.streams(for: new)
        XCTAssertEqual(streams.first?.host(), "other.example")
    }

    /// What's playing is the old account's, so the new one waits until it's
    /// left, as a removal does.
    func testAnotherAccountWaitsWhileItPlays() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.playing = there
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
        phone.store.rename(id, to: "Moved")
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlist(there)?.server.host(), "tv.example")
        XCTAssertEqual(tv.names, ["Moved"], "The rest doesn't wait")
        // What's hidden on the new account isn't about this one's channels.
        let channel = try XCTUnwrap(phone.store.broadcasts(in: .playlist(id: id)).first { !$0.isHeading })
        phone.now += 60
        XCTAssertNotNil(phone.store.hideChannel(channel.id))
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.hiddenChannelCount(in: there), 0)
        let scope = try XCTUnwrap(tv.scope), record = try cloud.record
        let synced = try XCTUnwrap(record.playlists(LivePlaylistsRecord.name(server: scope.server, profile: scope.profile)))
        XCTAssertEqual(synced.playlists.values.first?.login?.value?.server, "http://other.example", "And it isn't put back")
        // Nor is what's hidden here about the new account's.
        tv.store.open(there)
        try await until { tv.store.status(of: there) == .ready }
        let last = try XCTUnwrap(tv.store.broadcasts(in: .playlist(id: there)).last { !$0.isHeading && $0.streamID != channel.streamID })
        tv.now = phone.now + 60
        XCTAssertNotNil(tv.store.hideChannel(last.id))
        await inStep(phone, tv)
        XCTAssertTrue(tv.store.isHidden(last.id))
        XCTAssertFalse(phone.store.isHidden("\(LiveBroadcast.prefix)\(id).\(last.streamID)"))
        tv.playing = nil
        try await until { tv.store.playlist(there)?.server.host() == "other.example" }
        try await until { tv.store.isHidden("\(LiveBroadcast.prefix)\(there).\(channel.streamID)") }
    }

    /// A playlist that has moved to another account keeps its name between the
    /// devices, and one added with the old login is another playlist.
    func testTheOldLoginAddedElsewhereIsAnotherPlaylist() async throws {
        for isLate in [false, true] {
            let (phone, tv, cloud) = try devices(), id = try await phone.add(name: "Moved")
            phone.now += 60
            try await phone.store.signIn(id, .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
            phone.favourite(1, on: "other.example")
            tv.now += 120
            try await tv.add(name: "New")
            tv.favourite(5)
            if isLate {
                // The phone's arrives between the TV's look and its save.
                await phone.synchronize()
                let theirs = cloud.payload
                cloud.payload = nil
                cloud.beforeSave = {
                    cloud.payload = theirs
                    cloud.version += 1
                }
                await tv.synchronize()
            }
            await inStep(phone, tv)
            for device in [phone, tv] {
                XCTAssertEqual(Set(device.names), ["Moved", "New"], device.name)
                XCTAssertEqual(Set(device.store.playlists.compactMap { $0.server.host() }), ["tv.example", "other.example"], device.name)
                let owners = device.store.favourites.compactMap { favourite in LiveBroadcast.parts(of: favourite.id).flatMap { device.store.playlist($0.playlistID)?.name } }
                XCTAssertEqual(owners.sorted(), ["Moved", "New"], device.name)
            }
        }
    }

    /// One added here that the others moved to another account since is still
    /// the same playlist.
    func testAPlaylistMovedElsewhereIsStillTheSameOne() async throws {
        let (phone, tv, _) = try devices(), id = try await tv.add()
        await tv.synchronize()
        await phone.synchronize()
        phone.now += 60
        try await phone.store.signIn(try XCTUnwrap(phone.id()), .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
        await inStep(phone, tv)
        for device in [phone, tv] { XCTAssertEqual(device.store.playlists.map { $0.server.host() }, ["other.example"], device.name) }
        XCTAssertEqual(tv.store.playlists.map(\.id), [id])
    }

    /// Two devices can change one thing at the same moment, and then have to
    /// agree on one of them.
    func testChangesAtTheSameMomentEndUpTheSame() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add()
        for stream in [1, 5, 6] { phone.favourite(stream) }
        await inStep(phone, tv)
        phone.now += 60
        tv.now = phone.now
        for (device, name, interval, moved) in [(phone, "Quay", LiveRefreshInterval.sixHours, 5), (tv, "Pier", .twelveHours, 6)] {
            let id = try XCTUnwrap(device.id())
            device.store.rename(id, to: name)
            device.store.setRefreshInterval(interval, of: id)
            device.store.moveFavourite("broadcast.\(id).\(moved)", to: 0)
        }
        await inStep(phone, tv)
        let here = try XCTUnwrap(phone.id()), there = try XCTUnwrap(tv.id())
        XCTAssertEqual(phone.names, tv.names)
        XCTAssertEqual(phone.store.refreshInterval(of: here), tv.store.refreshInterval(of: there))
        XCTAssertEqual(phone.favourites, tv.favourites)
        XCTAssertEqual(phone.favourites.count, 3)
    }

    /// Taken away and added again, a favourite is a new one everywhere.
    func testAFavouriteAddedAgainHasItsNewDate() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add()
        phone.favourite(1)
        phone.now += 60
        phone.favourite(5)
        await inStep(phone, tv)
        phone.now += 60
        phone.favourite(1, false)
        phone.now += 60
        phone.favourite(1)
        phone.store.setFavouriteSort(.added)
        await inStep(phone, tv)
        XCTAssertEqual(phone.favourites, ["Harbour One", "Tide"])
        XCTAssertEqual(tv.favourites, phone.favourites)
    }

    /// One marked elsewhere is the channel this device's own list has.
    func testAFavouriteFromElsewhereHasItsNameAndLogo() async throws {
        let (phone, tv, _) = try devices()
        try await phone.add()
        await inStep(phone, tv)
        services["tv.example"]?.channels[0]["name"] = "Harbour One HD"
        services["tv.example"]?.channels[0]["stream_icon"] = "http://art.example/one.png"
        let there = try XCTUnwrap(tv.id())
        tv.store.open(there)
        try await until { tv.store.status(of: there) == .ready }
        phone.favourite(1)
        await inStep(phone, tv)
        XCTAssertEqual(tv.favourites, ["Harbour One HD"])
        XCTAssertEqual(tv.store.broadcasts(in: .favourites).first?.logoURL, "http://art.example/one.png")
        await inStep(phone, tv)
        XCTAssertEqual(phone.favourites, ["Harbour One"], "Its own list has it so")
    }

    /// Put off in Low Data Mode, a guide from another device isn't being read.
    func testAGuideThatIsPutOffIsntBusy() async throws {
        let (phone, tv, _) = try devices(), id = try await phone.add()
        phone.guides.answer = Self.guide
        try await phone.store.addExternalGuide("http://epg.example/guide", to: id)
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        tv.guides.next = .later
        tv.guides.answer = Self.guide
        tv.store.open(there)
        try await until { tv.guides.asked.count == 1 && tv.store.refreshState(of: there)?.running == nil }
        XCTAssertEqual(tv.store.externalGuide(of: there)?.isRefreshing, false)
        XCTAssertNil(tv.store.externalGuide(of: there)?.problem)
        tv.now += 3600
        tv.store.open(there)
        try await until { tv.store.externalGuide(of: there)?.summary.matched == 1 }
    }

    // MARK: Profiles and iCloud accounts

    func testAnotherProfileNeverSeesThemAndASwitchPartWayLosesNothing() async throws {
        let (phone, tv, cloud) = try devices(), server = phone.accounts[0].serverID
        let other = TVSavedAccount(id: "second", serverID: server, userID: "user2", username: "b",
                                   profile: UserProfile(id: "second", name: "b", avatarEmoji: nil, hasPin: false, isChild: false, isPrimary: false),
                                   requiresLogin: false)
        for device in [phone, tv] { device.accounts.append(other) }
        try await phone.add(name: "First's")
        let mine = try XCTUnwrap(tv.scope), theirs = LiveScope(server: server, profile: "second")
        await phone.synchronize()
        // The TV changes profile while the record is on its way.
        cloud.duringRead = { tv.scope = theirs }
        await tv.synchronize()
        XCTAssertEqual(tv.names, [])
        XCTAssertNil(tv.defaults.data(forKey: LivePlaylistEnvironment.key(theirs)))
        XCTAssertEqual(try cloud.record.entries.count, 1)
        tv.scope = mine
        XCTAssertEqual(tv.names, ["First's"], "It arrived for the one it belongs to")
        XCTAssertEqual(tv.store.playlists.map { tv.password($0.id) }, ["tide-4417"])
        // Nor does anything go up while a profile is being changed.
        tv.isBusy = true
        tv.store.rename(try XCTUnwrap(tv.id()), to: "Busy")
        let saves = cloud.saves
        await tv.synchronize()
        XCTAssertEqual(cloud.saves, saves)
    }

    func testRemovingAProfileClearsItsPart() async throws {
        let (phone, tv, cloud) = try devices(), identity = identity(phone), scope = try XCTUnwrap(phone.scope)
        try await phone.add()
        await inStep(phone, tv)
        let removedAt = phone.now + 60
        phone.now += 61
        LivePlaylistStore.removeAll(server: scope.server, profile: scope.profile, environment: phone.environment)
        phone.relaunch()
        phone.accounts = []
        phone.sync.accountsSynchronized(removals: [identity: removedAt], own: [identity: removedAt])
        await phone.sync.running?.value
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-"))
        // A TV that was away has them still, and gives nothing back.
        tv.now += 120
        await tv.synchronize(removals: [identity: removedAt])
        XCTAssertEqual(tv.names, [])
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-"))
        // What's added after signing in again stays.
        try await tv.add(name: "Since")
        await tv.synchronize()
        phone.accounts = tv.accounts
        await phone.synchronize()
        XCTAssertEqual(phone.names, ["Since"])
    }

    /// A device that doesn't use Live asks iCloud for nothing. A profile
    /// removed on it is still gone when it does, even one that's back.
    func testAProfileRemovedWhereLiveIsOffStaysRemoved() async throws {
        let (phone, tv, cloud) = try devices(), identity = identity(phone), accounts = tv.accounts
        try await phone.add()
        await phone.synchronize()
        let reads = cloud.reads, removedAt = phone.now + 60
        tv.isLiveOn = false
        // Nothing is read there but to clear a removed profile's playlists,
        // and none come to the device.
        await tv.synchronize()
        XCTAssertEqual(cloud.reads, reads)
        tv.accounts = []
        await tv.synchronize(own: [identity: removedAt])
        XCTAssertGreaterThan(cloud.reads, reads)
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-"))
        XCTAssertEqual(tv.names, [])
        let cleared = cloud.reads
        tv.now += 600
        await tv.synchronize()
        XCTAssertEqual(cloud.reads, cleared, "Once it's done, it isn't read again")
        tv.relaunch()
        tv.now += 120
        tv.accounts = accounts
        tv.isLiveOn = true
        await tv.synchronize()
        XCTAssertEqual(tv.names, [])
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-"))
    }

    func testAnotherICloudAccountTakesNothingOffTheDevice() async throws {
        let (phone, tv, cloud) = try devices(), another = FakeCloud()
        another.user = "someone else"
        try await phone.add(name: "Mine")
        phone.favourite(1)
        await inStep(phone, tv)
        // There, somebody removed the same playlist long after.
        let elsewhere = try device("else", another, server: phone.accounts[0].serverID)
        let theirs = try await elsewhere.add()
        elsewhere.now += 3600
        elsewhere.store.remove(theirs)
        try await elsewhere.add("other.example", name: "Theirs")
        await elsewhere.synchronize()

        // This phone moves to that account.
        let kept = cloud.payload
        (cloud.payload, cloud.user, cloud.version) = (another.payload, another.user, 99)
        phone.sync.cloudAccountChanged()
        await phone.synchronize()
        XCTAssertEqual(Set(phone.names), ["Mine", "Theirs"])
        XCTAssertEqual(phone.favourites, ["Harbour One"])
        // Signed out, everything stays.
        cloud.failsToRead = true
        phone.sync.cloudAccountChanged()
        await phone.synchronize()
        XCTAssertEqual(phone.names.count, 2)
        // One removed under the first account isn't a removal in the next.
        cloud.failsToRead = false
        (cloud.payload, cloud.user, cloud.version) = (kept, "someone", 200)
        tv.sync.cloudAccountChanged()
        await tv.synchronize()
        XCTAssertEqual(tv.names, ["Mine"])
    }

    // MARK: Hiding and order

    /// The categories and the channels in the playlist's own list.
    private func shown(_ device: Device, line: UInt = #line) async throws -> [String] {
        let id = try XCTUnwrap(device.id(), line: line)
        if device.store.status(of: id) != .ready { await device.store.refresh(id) }
        return device.store.groups(in: id).map(\.id) + device.store.broadcasts(in: .playlist(id: id)).map(\.name)
    }

    func testWhatsHiddenAndItsOrderReachTheOtherDevice() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add(), second = try await phone.add("other.example", name: "Other")
        await inStep(phone, tv)
        XCTAssertEqual(try cloud.record.entries.count, 1, "Nothing is hidden yet, so there's no entry for it")
        _ = try await shown(tv)
        phone.store.hideCategory("2", in: id)
        phone.store.hideChannel("broadcast.\(id).5")
        phone.store.moveCategoryToTop("4", in: id)
        phone.store.movePlaylist(second, by: -1)
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id()), wanted = ["4", "1", "3", "Lantern", "Gull"]
        for device in [phone, tv] {
            let shown = try await shown(device)
            XCTAssertEqual(shown, wanted, device.name)
            XCTAssertEqual(device.names.first, "Other", device.name)
            XCTAssertEqual(device.store.sort(of: try XCTUnwrap(device.id())), .custom, device.name)
        }
        XCTAssertEqual(try cloud.record.entries.count, 2)
        let saves = cloud.saves
        await inStep(phone, tv, times: 3)
        XCTAssertEqual(cloud.saves, saves, "nothing changed, so nothing is sent")

        // Both change something before they meet, and both are kept.
        phone.store.hideCategory("3", in: id)
        phone.store.showChannel("broadcast.\(id).5")
        tv.now += 5
        tv.store.hideChannel("broadcast.\(there).6")
        tv.store.setCategory("2", in: there, isHidden: false)
        await inStep(phone, tv)
        for device in [phone, tv] {
            let shown = try await shown(device)
            XCTAssertEqual(shown, ["4", "1", "2", "Harbour One", "Harbour Two", "## X ##", "Tide"], device.name)
        }
        // Hide All on one, and then a reset on the other.
        tv.store.setAllCategories(in: there, areHidden: true)
        await inStep(tv, phone)
        XCTAssertEqual(phone.store.groups(in: id), [])
        XCTAssertTrue(phone.store.hidesNewCategories(in: id))
        phone.store.resetSidebar(id)
        await inStep(phone, tv)
        for device in [phone, tv] {
            let shown = try await shown(device)
            XCTAssertEqual(shown.count, 10, device.name)
            XCTAssertEqual(device.store.sort(of: try XCTUnwrap(device.id())), .playlist, device.name)
        }
        // It's all still here after a restart.
        phone.store.hideCategory("3", in: id)
        await inStep(phone, tv)
        tv.relaunch()
        let kept = try await shown(tv)
        XCTAssertFalse(kept.contains("3"))
    }

    /// A name given on one is seen on the other, its own row drawn again, and
    /// going back to the playlist's stays gone back.
    /// Groups are in an entry of their own, which versions before them leave as
    /// it is.
    func testGroupsReachTheOtherDevice() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add(), other = try await phone.add("other.example")
        phone.store.addGroup(named: "Footy Night", with: "broadcast.\(id).1")
        phone.now += 1
        phone.store.addGroup(named: "Sunday", with: "broadcast.\(other).4")
        let footy = phone.store.channelGroups[0].id, sunday = phone.store.channelGroups[1].id
        phone.now += 1
        phone.store.setInGroup(footy, "broadcast.\(other).5", true)
        func lists(_ device: Device) -> [String] {
            device.store.channelGroups.map { group in group.name + ": " + device.store.channels(in: .channelGroup(id: group.id)).map(\.name).joined(separator: ", ") }
        }
        await inStep(phone, tv)
        XCTAssertEqual(lists(tv), ["Footy Night: Harbour One, Tide", "Sunday: Lantern"])
        XCTAssertEqual(Set(try cloud.record.entries.keys.map { $0.hasSuffix(".groups") }), [true, false])
        let main = try XCTUnwrap(cloud.record.entries.first { !$0.key.hasSuffix(".groups") })
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(main.value), as: UTF8.self).contains("Footy"), "A version before them sees what it always did")
        let saves = cloud.saves
        await inStep(phone, tv, times: 3)
        XCTAssertEqual(cloud.saves, saves, "Nothing changed, so nothing is sent")

        // Both change one before they meet, and nothing is lost.
        _ = try await shown(tv)
        tv.now += 60
        tv.store.setInGroup(footy, "broadcast.\(tv.id() ?? "").2", true)
        tv.store.moveGroup(sunday, by: -1)
        phone.now += 30
        phone.store.renameGroup(footy, to: "Match Night")
        phone.store.setInGroup(footy, "broadcast.\(id).1", false)
        await inStep(phone, tv)
        XCTAssertEqual(lists(phone), ["Sunday: Lantern", "Match Night: Tide, Harbour Two"])
        XCTAssertEqual(lists(tv), lists(phone))

        // Deleted while it's open there.
        tv.store.choose(.channelGroup(id: sunday))
        phone.now += 120
        phone.store.deleteGroup(sunday)
        await inStep(phone, tv)
        XCTAssertEqual(lists(tv), ["Match Night: Tide, Harbour Two"])
        XCTAssertEqual(tv.store.section, .favourites)
        // A playlist that's removed takes its channels out everywhere, and
        // what's left is still there after a launch.
        phone.now += 10
        phone.store.remove(other)
        await inStep(phone, tv)
        tv.relaunch()
        await inStep(phone, tv)
        XCTAssertEqual(lists(tv), ["Match Night: Harbour Two"])
        XCTAssertEqual(lists(phone), lists(tv))
    }

    private func connect(_ device: Device, _ id: String, key: String = "tide-key", user: String = "blur") throws {
        device.now += 5
        try device.store.connectRecording(.init(server: URL(string: "http://tv.example")!, user: user, access: .record, isAdmin: true), key: key, to: id)
    }

    /// Connected on one device, it records on the other, until either
    /// disconnects.
    func testRecordingReachesTheOtherDevice() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        try connect(phone, id)
        // What the server said of the key here stays here.
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.recordingLink(of: there), phone.store.recordingLink(of: id))
        XCTAssertEqual(tv.store.recordingLogin(of: there), .init(server: URL(string: "http://tv.example")!, key: "tide-key"))
        XCTAssertEqual(try cloud.record.entries.count, 2)
        tv.store.recordingNeedsSignIn(there)
        let saves = cloud.saves
        await inStep(phone, tv, times: 3)
        XCTAssertEqual(cloud.saves, saves, "nothing changed, so nothing is sent")
        XCTAssertEqual(phone.store.recordingLink(of: id)?.needsSignIn, false)
        tv.relaunch()
        XCTAssertEqual(tv.store.recordingLink(of: there)?.needsSignIn, true)

        try connect(tv, there, key: "tide-new")
        await inStep(tv, phone)
        XCTAssertEqual(phone.store.recordingLogin(of: id)?.key, "tide-new")
        phone.keychain[LivePlaylistEnvironment.recordingSecret(id)] = nil
        await inStep(phone, tv)
        XCTAssertEqual(phone.store.recordingLogin(of: id)?.key, "tide-new", "one that was lost comes back")

        phone.now += 60
        phone.store.disconnectRecording(id)
        await inStep(phone, tv)
        for (device, id) in [(phone, id), (tv, there)] {
            XCTAssertNil(device.store.recordingLink(of: id), device.name)
            XCTAssertNil(device.password(LivePlaylistEnvironment.recordingSecret(id)), device.name)
        }
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-new"))
        // And it goes with its playlist.
        try connect(phone, id)
        await inStep(phone, tv)
        XCTAssertNotNil(tv.store.recordingLogin(of: there))
        phone.now += 5
        phone.store.remove(id)
        await inStep(phone, tv)
        XCTAssertEqual(tv.keychain, [:])
        XCTAssertEqual(phone.keychain, [:])
        XCTAssertEqual(try cloud.record.entries.count, 1)
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-key"))
    }

    /// The key is for the account it was connected on, whichever device hears
    /// of what first.
    func testAnotherAccountLeavesTheRecordingKeyBehind() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        phone.now += 60
        try await phone.store.signIn(id, .init(address: "http://other.example", username: "harbour", password: "tide-4417"))
        tv.now += 120
        try connect(tv, there)
        await inStep(phone, tv)
        for (device, id) in [(phone, id), (tv, there)] {
            XCTAssertNil(device.store.recordingLink(of: id), device.name)
            XCTAssertNil(device.password(LivePlaylistEnvironment.recordingSecret(id)), device.name)
        }
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("tide-key"))

        // Back again, with a device that was away since it was connected there.
        let away = tv
        phone.now += 600
        try await phone.store.signIn(id, .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        try connect(phone, id)
        await inStep(phone, away)
        XCTAssertNotNil(away.store.recordingLogin(of: there))
        for host in ["other.example", "tv.example"] {
            phone.now += 600
            try await phone.store.signIn(id, .init(address: "http://" + host, username: "harbour", password: "tide-4417"))
            await phone.synchronize()
        }
        await inStep(away, phone)
        for (device, id) in [(phone, id), (away, there)] { XCTAssertNil(device.store.recordingLink(of: id), device.name) }

        // Moved and connected at once, the other device gets both together.
        phone.now += 600
        try await phone.store.signIn(id, .init(address: "http://tv.example", username: "harbour", password: "tide-4417"))
        try connect(phone, id, key: "tide-new")
        await phone.synchronize()
        await tv.synchronize()
        XCTAssertEqual(tv.store.recordingLogin(of: there)?.key, "tide-new")
    }

    func testARecordingKeyTheKeychainRefusesIsTriedAgain() async throws {
        let (phone, tv, _) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id())
        try connect(phone, id)
        tv.refusesKeychain = true
        await inStep(phone, tv)
        XCTAssertNil(tv.store.recordingLink(of: there))
        XCTAssertNotNil(phone.store.recordingLogin(of: id), "It was never a disconnection")
        tv.refusesKeychain = false
        try await until { tv.store.recordingLogin(of: there)?.key == "tide-key" }
        // One that can't be read is neither newer nor older.
        tv.locksKeychain = true
        try connect(phone, id, key: "tide-new")
        await inStep(phone, tv)
        XCTAssertEqual(tv.password(LivePlaylistEnvironment.recordingSecret(there)), "tide-key")
        tv.locksKeychain = false
        try await until { tv.store.recordingLogin(of: there)?.key == "tide-new" }
        XCTAssertEqual(phone.store.recordingLogin(of: id)?.key, "tide-new")
    }

    /// A record with no room for more still has the disconnection.
    func testADisconnectionGoesUpInAFullRecord() throws {
        func record(_ key: String?, hidden: Int) -> LivePlaylistsRecord {
            let account = Synced.account(server: "http://1", username: "u")
            var playlist = Synced.Playlist(login: .init(value: .init(server: "http://1", username: "u", password: "p"), at: 5)), choices = LiveSidebarChoices()
            for stream in 0..<hidden { choices.hide(channel: stream, "Channel \(stream)", at: 5) }
            playlist.sidebar = choices
            playlist.recordings[account] = .init(value: .init(account: account, login: key.map { .init(server: "s", user: "u", access: .record, isAdmin: false, key: $0) }), at: 7)
            var record = LivePlaylistsRecord()
            record.set(Synced(playlists: ["a": playlist]), for: "x")
            return record
        }
        let before = record("tide-key", hidden: 1), limit = 4_000
        for before in [before, LivePlaylistsRecord()] {
            let sent = try XCTUnwrap(try record(nil, hidden: 500).fitted(after: before, limit: limit))
            XCTAssertFalse(String(decoding: sent.data, as: UTF8.self).contains("tide-key"))
            XCTAssertEqual(sent.record.playlists("x")?.playlists["a"]?.recordings.count, 1)
            XCTAssertNil(sent.record.playlists("x")?.playlists["a"]?.recordings.values.first?.value?.login)
        }
    }

    /// An entry of a later version's is never written over.
    func testALaterRecordingEntryIsLeftAsItIs() throws {
        let playlists = Synced(playlists: ["a": .init(login: .init(value: .init(server: "http://1", username: "u", password: "p"), at: 5))])
        let later = #"{"v":5,"k":"recording","p":{"a":[7,{"account":1,"login":{"server":"s","user":"u","access":"everything","isAdmin":false,"key":"k"}}]}}"#
        var record = LivePlaylistsRecord(entries: ["x": .playlists(playlists)])
        record.entries["x.recording"] = try JSONDecoder().decode(LivePlaylistsRecord.Entry.self, from: Data(later.utf8))
        let before = record.entries["x.recording"]
        guard case .unknown? = before else { return XCTFail("It's read as \(String(describing: before))") }
        record.set(try XCTUnwrap(record.playlists("x")), for: "x")
        XCTAssertEqual(record.entries["x.recording"], before)
    }

    func testNamesReachTheOtherDevice() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        _ = try await shown(tv)
        let there = try XCTUnwrap(tv.id()), one = "broadcast.\(id).1", oneThere = "broadcast.\(there).1", revision = tv.store.guide.revision(oneThere)
        phone.store.rename(try XCTUnwrap(phone.store.renaming(channel: one)), to: "Footy Night")
        phone.store.rename(try XCTUnwrap(phone.store.renaming(.group(playlistID: id, groupID: "3"))), to: "Match Night")
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.viewerName(ofChannel: oneThere), "Footy Night")
        XCTAssertEqual(tv.store.viewerName(ofCategory: "3", in: there), "Match Night")
        XCTAssertEqual(tv.store.broadcast(oneThere)?.name, "Harbour One")
        XCTAssertGreaterThan(tv.store.guide.revision(oneThere), revision)
        XCTAssertEqual(try cloud.record.entries.count, 2, "With nothing hidden there's no entry for that")
        let saves = cloud.saves
        await inStep(phone, tv, times: 3)
        XCTAssertEqual(cloud.saves, saves, "Nothing changed, so nothing is sent")

        // Both change one before they meet. The later stays on both.
        phone.store.rename(try XCTUnwrap(phone.store.renaming(channel: one)), to: "Early")
        tv.now += 5
        tv.store.rename(try XCTUnwrap(tv.store.renaming(channel: oneThere)), to: "Late")
        await inStep(phone, tv)
        XCTAssertEqual([phone.store.viewerName(ofChannel: one), tv.store.viewerName(ofChannel: oneThere)], ["Late", "Late"])
        phone.now += 10
        phone.store.rename(try XCTUnwrap(phone.store.renaming(channel: one)), to: "")
        tv.relaunch()
        await inStep(phone, tv)
        XCTAssertNil(tv.store.viewerName(ofChannel: oneThere))
        phone.store.resetSidebar(id)
        await inStep(phone, tv)
        XCTAssertNil(tv.store.viewerName(ofCategory: "3", in: there))
    }

    /// Nothing moves under someone who has the category open.
    func testACategoryHiddenElsewhereStaysWhileItsOpen() async throws {
        let (phone, tv, _) = try devices(), id = try await phone.add()
        await inStep(phone, tv)
        let there = try XCTUnwrap(tv.id()), open = LiveSection.group(playlistID: there, groupID: "3")
        _ = try await shown(tv)
        tv.store.choose(open)
        phone.store.setAllCategories(in: id, areHidden: true)
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.section, open)
        XCTAssertEqual(tv.store.groups(in: there).map(\.id), ["3"])
        XCTAssertEqual(tv.store.broadcasts(in: open).map(\.name), ["Lantern"])
        XCTAssertEqual(tv.store.broadcasts(in: .playlist(id: there)), [])
        await tv.store.refresh(there)
        XCTAssertEqual(tv.store.section, open, "Nor when the list is read again")
        tv.store.choose(.favourites)
        XCTAssertEqual(tv.store.groups(in: there), [])
    }

    /// An earlier version puts back a playlist without its choices, and shows
    /// the playlist's order for the viewer's own. Neither is a change.
    func testAnEarlierVersionOnOneDeviceLosesNothing() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add(), scope = try XCTUnwrap(tv.scope)
        phone.store.moveCategoryToTop("4", in: id)
        phone.store.hideCategory("2", in: id)
        await inStep(phone, tv)
        // What it saves on the device is without what it doesn't know.
        let key = LivePlaylistEnvironment.key(scope)
        var saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: try XCTUnwrap(tv.defaults.data(forKey: key))) as? [String: Any])
        saved["entries"] = try XCTUnwrap(saved["entries"] as? [[String: Any]]).map { $0.filter { !["sidebar", "isCustomOrder"].contains($0.key) } }
        tv.defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: key)
        tv.relaunch()
        XCTAssertEqual(tv.store.sort(of: try XCTUnwrap(tv.id())), .playlist)
        let saves = cloud.saves
        await inStep(tv, phone)
        XCTAssertEqual(cloud.saves, saves)
        for device in [phone, tv] {
            let shown = try await shown(device)
            XCTAssertEqual(shown, ["4", "1", "3", "Lantern", "Tide", "Gull"], device.name)
        }
    }

    func testChoicesGoWithTheirPlaylistAndProfile() async throws {
        let (phone, tv, cloud) = try devices(), id = try await phone.add(), removedAt = phone.now + 600
        phone.store.hideCategory("2", in: id)
        await inStep(phone, tv)
        phone.now += 5
        phone.store.remove(id)
        await inStep(phone, tv)
        XCTAssertEqual(try cloud.record.entries.count, 1)
        // Added again, nothing is hidden on it.
        phone.now += 5
        let again = try await phone.add()
        await inStep(phone, tv)
        XCTAssertEqual(phone.store.groups(in: again).count, 4)
        phone.store.hideCategory("3", in: again)
        await inStep(phone, tv)
        XCTAssertEqual(try cloud.record.entries.count, 2)
        // The profile is deleted.
        let identity = identity(phone), scope = try XCTUnwrap(phone.scope)
        LivePlaylistStore.removeAll(server: scope.server, profile: scope.profile, environment: phone.environment)
        phone.relaunch()
        phone.accounts = []
        await phone.synchronize(own: [identity: removedAt])
        XCTAssertEqual(try cloud.record.entries.count, 1)
        XCTAssertFalse(String(decoding: try XCTUnwrap(cloud.payload), as: UTF8.self).contains("sidebar"))
    }

    // MARK: What it leaves alone

    func testARecordItCantReadIsNeverWrittenOver() async throws {
        let (phone, _, cloud) = try devices()
        try await phone.add()
        for damaged in ["", "{}", #"{"v":2,"p":{}}"#, "not json"] {
            cloud.payload = Data(damaged.utf8)
            await phone.synchronize()
            XCTAssertEqual(cloud.payload, Data(damaged.utf8), damaged)
            XCTAssertEqual(phone.store.playlists.count, 1)
        }
        // A later version's entry for this profile is kept as it came, and the
        // other profiles still sync.
        let name = LivePlaylistsRecord.name(server: phone.accounts[0].serverID, profile: "profile")
        cloud.payload = Data(#"{"v":1,"p":{"\#(name)":{"v":9,"new":[1,2]}}}"#.utf8)
        let before = cloud.payload
        await phone.synchronize()
        XCTAssertEqual(cloud.payload, before)
        XCTAssertEqual(phone.store.playlists.count, 1)
        // One too large for iCloud is never sent.
        cloud.payload = nil
        phone.store.rename(try XCTUnwrap(phone.id()), to: String(repeating: "x", count: LivePlaylistsRecord.sizeLimit))
        await phone.synchronize()
        XCTAssertNil(cloud.payload)
    }

    func testWhateverFailsItStaysAndGoesUpLater() async throws {
        let (phone, tv, cloud) = try devices()
        try await phone.add()
        cloud.failsToRead = true
        await phone.synchronize()
        cloud.failsToRead = false
        cloud.failsToSave = true
        await phone.synchronize()
        XCTAssertEqual(phone.store.playlists.count, 1)
        XCTAssertNil(cloud.payload)
        cloud.failsToSave = false
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 1)
        // A change made while a read is on its way is part of it.
        cloud.duringRead = { phone.store.rename(phone.id()!, to: "During") }
        await inStep(phone, tv)
        XCTAssertEqual(tv.names, ["During"])
    }

    /// Someone with no playlist and Live turned off costs iCloud nothing, and
    /// nothing is read before the saved profiles have synced.
    func testNothingIsAskedForWithoutAReason() async throws {
        let (phone, tv, cloud) = try devices()
        tv.isLiveOn = false
        tv.settle = .milliseconds(5)
        tv.relaunch()
        await tv.synchronize()
        tv.sync.playlistsChanged()
        // The check that waits a moment has been made, and then whatever it
        // started.
        await tv.sync.pending?.value
        await tv.sync.running?.value
        XCTAssertEqual(cloud.reads, 0)
        tv.settle = .seconds(600)
        tv.relaunch()
        XCTAssertTrue(tv.defaults.dictionaryRepresentation().keys.filter { $0.contains("livePlaylists") }.isEmpty)
        // With Live on it looks, and leaves no record behind.
        tv.isLiveOn = true
        await tv.synchronize(removals: ["someone": tv.now])
        XCTAssertEqual(cloud.reads, 1)
        XCTAssertNil(cloud.payload)
        try await phone.add()
        await phone.sync.running?.value
        XCTAssertEqual(cloud.reads, 1)
        // Turned off again, nothing here is taken away.
        await inStep(phone, tv)
        tv.isLiveOn = false
        await inStep(phone, tv)
        XCTAssertEqual(tv.store.playlists.count, 1)
        #if targetEnvironment(simulator)
        XCTAssertNil(LivePlaylistCloudSync.Cloud.live, "A simulator never reaches iCloud")
        #endif
    }

    /// The other records never hold any of it, by their names or their rules
    /// for what they take in, and are the same bytes with and without.
    func testTheOtherRecordsAreUntouched() async throws {
        XCTAssertFalse(["account-vault-v1", "account-vault-profiles-v1", SyncedChoicesRecord.recordName].contains(LivePlaylistsRecord.recordName))
        let (phone, _, _) = try devices(), scope = try XCTUnwrap(phone.scope)
        try await phone.add()
        phone.favourite(1)
        await phone.synchronize()
        let ours = phone.defaults.dictionaryRepresentation().keys.filter { $0.contains("livePlaylists") }
        XCTAssertGreaterThan(ours.count, 1)
        let preferences = VividCloudPreferences.shared
        let taken = preferences.defaultsKeys(accounts: phone.accounts, remoteNames: ours.map { "defaults|" + $0 })
        XCTAssertFalse(taken.isEmpty)
        XCTAssertTrue(taken.isDisjoint(with: ours))

        // The same again in the app's own settings, which that sync reads,
        // beside a list of Vivid's own channels.
        let key = LivePlaylistEnvironment.key(scope), channels = LiveChannelsSync.key(server: scope.server, profile: scope.profile)
        let service = "playlists-apart-" + UUID().uuidString, keychain = SharedKeychain(service: service, accessGroup: nil)
        addTeardownBlock {
            UserDefaults.standard.removeObject(forKey: key)
            SharedDefaults.shared.removeObject(forKey: channels)
            SharedKeychain(service: service, accessGroup: nil).delete("vivid.cloud.preferences.ledger.v1")
        }
        SharedDefaults.shared.set(try XCTUnwrap(LiveChannelsDocument.cleared(at: phone.now).encoded), forKey: channels)
        let vault = VividCloudPreferences(keychain: keychain)
        func captured() throws -> [String: Data?] { try vault.capture(accounts: phone.accounts).entries.mapValues(\.value) }
        let without = try captured()
        XCTAssertNotNil(without["defaults|" + channels] ?? nil, "Live's own channels are in it")
        UserDefaults.standard.set(phone.defaults.data(forKey: key), forKey: key)
        let with = try captured()
        XCTAssertEqual(with, without)
        XCTAssertFalse(with.values.contains { $0.map { String(decoding: $0, as: UTF8.self).contains("tv.example") } ?? false })

        // And the choices, as their own sync sends them.
        let chosen = try await choices(from: phone.defaults, for: phone.accounts[0])
        let alone = try await choices(from: try suite(), for: phone.accounts[0])
        XCTAssertEqual(chosen, alone)
        XCTAssertFalse(chosen.entries.isEmpty)
    }

    @MainActor private final class Kept { var payload: Data? }

    /// What the playback choices' sync puts in its record from these settings.
    private func choices(from defaults: UserDefaults, for account: TVSavedAccount) async throws -> SyncedChoicesRecord {
        let kept = Kept(), series = SeriesTrackPreferences(defaults: defaults)
        series.update(profile: account.id, series: "series", now: Date(timeIntervalSince1970: 1_800_000_000)) { $0.audio = "ja" }
        let sync = ChoicesCloudSync(cloud: .init(user: { "someone" }, read: { (kept.payload, CKRecord(recordType: "Test")) }, save: { data, _ in
            kept.payload = data
            return true
        }), defaults: defaults, series: series, accounts: { [account] }, isBusy: { false }, playerScope: { _ in nil }, activeScope: { nil },
                                    settle: .zero, spacing: .zero)
        sync.accountsSynchronized(removals: [:], own: [:], session: sync.session)
        await sync.running?.value
        return try JSONDecoder().decode(SyncedChoicesRecord.self, from: try XCTUnwrap(kept.payload))
    }

    /// The logins are in the payload and nowhere else.
    func testNothingElseHoldsALogin() async throws {
        let began = Date(), (phone, tv, cloud) = try devices()
        let id = try await phone.add()
        phone.guides.answer = Self.guide
        try await phone.store.addExternalGuide("http://epg.example/guide?key=tide-9", to: id)
        try connect(phone, id)
        await inStep(phone, tv)
        XCTAssertNotNil(tv.store.recordingLogin(of: tv.id() ?? ""))
        cloud.failsToRead = true
        await inStep(phone, tv)
        for device in [phone, tv] {
            let settings = device.defaults.dictionaryRepresentation().values.map { ($0 as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "\($0)" }
            XCTAssertTrue(settings.contains { $0.contains("tv.example") })
            XCTAssertFalse(settings.contains { $0.contains("tide-") || $0.contains("epg.example") })
        }
        let record = try cloud.record
        for value in [record] + Array(record.entries.values) as [Any] {
            var dumped = "\(value)"
            dump(value, to: &dumped)
            XCTAssertFalse(dumped.contains("tide-") || dumped.contains("harbour"), dumped)
        }
        let log = try OSLogStore(scope: .currentProcessIdentifier)
        let lines = try log.getEntries(at: log.position(date: began), matching: NSPredicate(format: "composedMessage CONTAINS 'tide-'"))
        XCTAssertEqual(lines.map(\.composedMessage), [])
    }

    // MARK: The rules by themselves

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            return LiveHash.mix(state)
        }
    }

    /// Any two copies merge the same in either order, and an old copy that
    /// comes back changes nothing.
    func testMergingGivesTheSameWhicheverWayRound() throws {
        var random = Random(state: 7)
        let now = Date(timeIntervalSince1970: 0.02)
        func copy() -> Synced {
            func time() -> Int64 { Int64.random(in: 1...12, using: &random) }
            func dated<Value>(_ values: [Value]) -> Synced.Dated<Value>? {
                Bool.random(using: &random) ? .init(value: Int.random(in: 0...4, using: &random) == 0 ? nil : values.randomElement(using: &random), at: time()) : nil
            }
            var synced = Synced()
            for id in ["a", "b", "c"] where Int.random(in: 0...3, using: &random) > 0 {
                synced.playlists[id] = .init(
                    login: dated(["1", "2"].map { .init(server: "http://\($0)", username: "u", password: "p" + $0) }).flatMap { $0.value == nil ? nil : $0 },
                    name: dated(["x", "y"]), sort: dated(["name", "playlist"]), guide: dated(["g", "h"]),
                    removedAt: Int.random(in: 0...2, using: &random) == 0 ? time() : nil)
                for server in ["1", "2"] where Int.random(in: 0...2, using: &random) == 0 {
                    let account = Synced.account(server: "http://" + server, username: "u"), key: String? = [nil, "k", "l"].randomElement(using: &random) ?? nil
                    synced.playlists[id]?.recordings[account] = .init(value: .init(account: account, login: key.map {
                        .init(server: "s", user: "u", access: .record, isAdmin: false, key: $0)
                    }), at: time())
                }
                for stream in 1...2 where Bool.random(using: &random) {
                    synced.favourites["broadcast.\(id).\(stream)"] = dated([.init(name: "n"), .init(name: "m", addedAt: 3)])
                }
            }
            synced.order = dated([synced.favourites.keys.sorted(), synced.favourites.keys.sorted().reversed()])
            synced.resetAt = Int.random(in: 0...6, using: &random) == 0 ? time() : nil
            return synced
        }
        continueAfterFailure = false
        for _ in 0..<3000 {
            let (a, b) = (copy(), copy())
            let one = Synced.merged(a, b, now: now), other = Synced.merged(b, a, now: now)
            XCTAssertEqual(try JSONEncoder.sorted.encode(one), try JSONEncoder.sorted.encode(other))
            XCTAssertEqual(try JSONEncoder.sorted.encode(Synced.merged(one, one, now: now)), try JSONEncoder.sorted.encode(one))
            XCTAssertEqual(one.playlists.mapValues(\.recordings), other.playlists.mapValues(\.recordings))
            for copy in [a, b] {
                XCTAssertEqual(Synced.merged(one, copy, now: now).playlists.mapValues(\.recordings), one.playlists.mapValues(\.recordings))
                XCTAssertEqual(try JSONEncoder.sorted.encode(Synced.merged(one, copy, now: now)), try JSONEncoder.sorted.encode(one))
            }
            // No two of one account are left, and nothing older than a
            // removal is.
            let accounts = one.playlists.values.compactMap { $0.login?.value?.server }
            XCTAssertEqual(Set(accounts).count, accounts.count)
            for playlist in one.playlists.values {
                let account = playlist.login?.value.map { Synced.account(server: $0.server, username: $0.username) }
                XCTAssertTrue(playlist.recordings.keys.allSatisfy { $0 == account }, "a key for another account")
            }
            for playlist in one.playlists.values { if let removed = playlist.removedAt, let login = playlist.login { XCTAssertGreaterThan(login.at, removed) } }
            var apart = one
            let recordings = apart.splitRecordings(), data = try JSONEncoder.sorted.encode(one)
            XCTAssertEqual(try JSONDecoder().decode(Synced.self, from: data), apart, "the keys are never in with the rest")
            if let recordings { apart.join(try JSONDecoder().decode(SyncedRecordings.self, from: JSONEncoder.sorted.encode(recordings))) }
            XCTAssertEqual(apart, one)
        }
    }

    /// The first card's removal is still known when the last one goes, however
    /// much later that is, so no login is left in iCloud.
    func testCardsRemovedYearsApartLeaveNoLogin() throws {
        let day: TimeInterval = 24 * 3600, first = Date(timeIntervalSince1970: 1_800_000_000), last = first + 400 * day
        let login = Synced.Dated(value: Synced.Login(server: "http://tv.example", username: "harbour", password: "tide-4417"),
                                 at: Synced.milliseconds(first) - 1)
        var synced = Synced()
        synced.playlists["a"] = .init(login: login)
        synced.owners = ["one", "two"]
        var record = LivePlaylistsRecord(entries: ["name": .playlists(synced)])
        record.apply(["one": first], current: ["two"], now: first)
        record.apply([:], current: ["two"], now: first + 380 * day)
        XCTAssertEqual(record.playlists("name")?.playlists["a"]?.login, login, "The other card still has it")
        record.apply(["two": last], current: [], now: last)
        XCTAssertEqual(record.playlists("name")?.playlists.isEmpty, true)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(record), as: UTF8.self).contains("tide-"))
        // Neither is remembered for ever.
        record.apply([:], current: [], now: last + 366 * day)
        XCTAssertEqual(record.removals, [:])
    }

    func testARemovalIsForgottenAfterAYear() {
        let removed = Date(timeIntervalSince1970: 1_800_000_000), at = Synced.milliseconds(removed)
        let old = Synced(playlists: ["a": .init(removedAt: at)], favourites: ["series.s": .init(value: nil, at: at)])
        XCTAssertFalse(Synced.merged(old, Synced(), now: removed + 300 * 24 * 3600).isEmpty)
        XCTAssertTrue(Synced.merged(old, Synced(), now: removed + 366 * 24 * 3600).isEmpty)
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return encoder
    }
}
