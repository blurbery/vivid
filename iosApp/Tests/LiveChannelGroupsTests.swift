import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The viewer's own groups of channels: what the store does with them, and what
/// the sidebar lists. Two devices sharing them are in
/// `LivePlaylistCloudSyncTests`.
@MainActor
final class LiveChannelGroupsTests: XCTestCase {
    @MainActor private final class Saved {
        var data: Data?
        var passwords: [String: String] = [:]
        var library: [LiveChannel] = []
        var edits = 0
    }

    private let saved = Saved()
    private let service = StandInXtream()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> LivePlaylistStore {
        let saved = saved
        return LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, now: { [weak self] in self?.now ?? Date() }, client: service.client,
            disk: LivePlaylistDiskCache(folder: nil), load: { _ in saved.data }, save: { data, _ in saved.data = data }, password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            }, removePassword: { saved.passwords[$0] = nil }, library: { saved.library }, edited: { saved.edits += 1 }
        ))
    }

    private func add(_ store: LivePlaylistStore, _ user: String = "harbour") async throws -> String {
        try await store.add(.init(address: "http://tv.example", username: user, password: "tide-4417")).id
    }

    private func names(_ store: LivePlaylistStore, _ group: String) -> [String] { store.channels(in: .channelGroup(id: group)).map(\.name) }

    func testAGroupHasChannelsFromAnyPlaylist() async throws {
        let store = makeStore(), model = LiveSidebarModel(store: store), first = try await add(store), second = try await add(store, "sunset")
        XCTAssertEqual(store.addGroup(named: "  Footy   Night ", with: "broadcast.\(first).1"), .done)
        let group = try XCTUnwrap(store.channelGroups.first), section = LiveSection.channelGroup(id: group.id)
        XCTAssertEqual(group.name, "Footy Night")
        XCTAssertEqual(store.setInGroup(group.id, "broadcast.\(second).5", true), .done)
        XCTAssertEqual(store.setInGroup(group.id, "broadcast.\(second).5", true), .nothing, "It's there already")
        XCTAssertEqual(store.setInGroup(group.id, "broadcast.\(second).99", true), .nothing, "Not a channel")
        XCTAssertEqual(names(store, group.id), ["Harbour One", "Tide"])
        XCTAssertTrue(store.isInGroup(group.id, "broadcast.\(second).5"))
        XCTAssertFalse(store.isFavourite("broadcast.\(first).1"), "Favourites is something else")

        // Under Favourites in the sidebar, and a guide of its own.
        XCTAssertEqual(model.rows[2], .init(id: .section(section), title: "Footy Night", symbol: "folder"))
        model.choose(section)
        XCTAssertEqual(model.section, section)
        XCTAssertEqual(LivePlaylistGuideList(section, in: store).indices.map { LivePlaylistGuideList(section, in: store)[$0].name }, ["Harbour One", "Tide"])
        // A hidden channel stays in it, as in Favourites.
        store.hideChannel("broadcast.\(first).1")
        XCTAssertEqual(names(store, group.id), ["Harbour One", "Tide"])

        // All of it is there after a launch, before any list has been read.
        XCTAssertEqual(names(makeStore(), group.id), ["Harbour One", "Tide"])
        store.setInGroup(group.id, "broadcast.\(first).1", false)
        XCTAssertEqual(names(store, group.id), ["Tide"])
        // A playlist takes its channels with it, and leaves the group.
        store.remove(second)
        XCTAssertEqual(names(store, group.id), [])
        XCTAssertEqual(store.channelGroups.map(\.name), ["Footy Night"])
    }

    func testGroupsAreRenamedMovedAndDeleted() async throws {
        let store = makeStore(), model = LiveSidebarModel(store: store), id = try await add(store), one = "broadcast.\(id).1"
        for name in ["A", "B", "C"] { store.addGroup(named: name, with: one) }
        XCTAssertEqual(store.addGroup(named: "  ", with: one), .nothing)
        let ids = store.channelGroups.map(\.id)
        func section(_ place: Int) -> LiveSection { .channelGroup(id: ids[place]) }
        XCTAssertFalse(model.canMove(section(0), by: -1))
        XCTAssertTrue(model.canMove(section(0), by: 1))
        model.move(section(2), by: -1)
        XCTAssertEqual(store.channelGroups.map(\.name), ["A", "C", "B"])
        XCTAssertFalse(model.canMove(section(1), by: 1))
        store.renameGroup(ids[2], to: "Sea")
        store.renameGroup(ids[0], to: " ")
        XCTAssertEqual(makeStore().channelGroups.map(\.name), ["A", "Sea", "B"])
        // The open one gives way to Favourites. The rest stay as they are.
        store.choose(section(2))
        store.deleteGroup(ids[2])
        XCTAssertEqual(store.section, .favourites)
        XCTAssertEqual(store.channelGroups.map(\.name), ["A", "B"])
        store.choose(section(2))
        XCTAssertEqual(store.section, .favourites, "It has gone")
        let edits = saved.edits
        store.deleteGroup(ids[2])
        store.moveGroup(ids[0], by: -1)
        XCTAssertEqual(saved.edits, edits)
    }

    func testThereIsALimit() async throws {
        let store = makeStore(), id = try await add(store), one = "broadcast.\(id).1"
        for place in 0..<LiveChannelGroup.limit { XCTAssertEqual(store.addGroup(named: "Group \(place)", with: one), .done) }
        XCTAssertEqual(store.addGroup(named: "One more", with: one), .tooManyGroups, "And not that there are too many channels")
        XCTAssertEqual(store.channelGroups.count, LiveChannelGroup.limit)
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data))
        // A thousand between them: one in each, and the rest in the first.
        document.channelGroups[0].channels = (0...(LiveChannelGroup.channelLimit - LiveChannelGroup.limit)).map { .init(id: "broadcast.\(id).\(1_000 + $0)") }
        XCTAssertEqual(document.channelGroups.reduce(0) { $0 + $1.channels.count }, LiveChannelGroup.channelLimit)
        saved.data = try JSONEncoder().encode(document)
        let full = makeStore(), first = document.channelGroups[0].id, second = document.channelGroups[1].id
        XCTAssertEqual(full.setInGroup(first, one, true), .tooMany)
        XCTAssertEqual(full.setInGroup(second, one, false), .done, "There's always a way to make room")
        XCTAssertEqual(full.setInGroup(first, one, true), .done)
        XCTAssertEqual(full.setInGroup(second, one, true), .tooMany)
    }

    #if os(iOS)
    /// VoiceOver hears what choosing a group does, as it can't see the tick.
    func testWhatVoiceOverSaysOfAGroup() {
        let menu = UIMenu(title: LiveGroups.addTitle, children: [UIMenu(options: .displayInline, children: [
            UIAction(title: "Footy", state: .on) { _ in }, UIAction(title: "Kids") { _ in }
        ])])
        XCTAssertEqual(LiveTouchChannels.actions(of: menu).map(\.name), ["\(LiveGroups.removeTitle), Footy", "\(LiveGroups.addTitle), Kids"])
    }
    #endif

    /// Taken away on another device while its menu was open.
    func testAChannelOfVividsOwnHasToBeHere() async throws {
        let store = makeStore(), id = try await add(store)
        store.addGroup(named: "Mixed", with: "broadcast.\(id).1")
        XCTAssertEqual(store.addGroup(named: "Gone", with: "gone"), .nothing)
        XCTAssertEqual(store.setInGroup(store.channelGroups[0].id, "gone", true), .nothing)
        XCTAssertEqual(store.channelGroups.map(\.name), ["Mixed"])
    }

    /// Two devices can make more between them than one may. Each keeps the
    /// same ones, and the newest wait in the record.
    func testWhatsOverTheLimitsWaits() {
        typealias Synced = SyncedPlaylists
        var synced = Synced()
        for place in 0...LiveChannelGroup.limit {
            synced.groups["g\(place)"] = .init(name: .init(value: "G", at: 5_000 - Int64(place)), channels: ["own\(place)": .init(value: .init(name: nil, addedAt: 10), at: 10)], madeAt: Int64(place))
        }
        XCTAssertEqual(Set(synced.groups.keys).subtracting(synced.groupsWithinLimits.groups), ["g\(LiveChannelGroup.limit)"], "The one made last")
        XCTAssertTrue(synced.groupsWithinLimits.waiting.isEmpty)
        synced.groups = ["a": .init(name: .init(value: "A", at: 1), channels: Dictionary(uniqueKeysWithValues: (0...LiveChannelGroup.channelLimit).map {
            ("own\($0)", .init(value: .init(name: nil, addedAt: Int64($0)), at: Int64($0)))
        }), madeAt: 1)]
        XCTAssertEqual(synced.groupsWithinLimits.waiting, [.init(group: "a", channel: "own\(LiveChannelGroup.channelLimit)")])
    }

    /// Renaming a group and taking out its first channel leaves it where it was.
    func testAGroupsPlaceGoesByWhenItWasMade() {
        var synced = SyncedPlaylists()
        synced.groups["b"] = .init(name: .init(value: "B", at: 2), channels: ["x": .init(value: .init(name: nil, addedAt: 2), at: 2)], madeAt: 2)
        synced.groups["a"] = .init(name: .init(value: "A again", at: 9), channels: ["y": .init(value: .init(name: nil, addedAt: 8), at: 8)], madeAt: 1)
        XCTAssertEqual(synced.orderedGroups.map(\.id), ["a", "b"])
        XCTAssertEqual(SyncedPlaylists.merged(.init(madeAt: 4), .init(madeAt: 3)).madeAt, 3)
    }

    /// Deleted on one device, added to on a second and renamed last on a third:
    /// it's the same whichever two meet first.
    func testAGroupThatComesBackHasWhatWasAddedToIt() {
        func record(_ name: String?, _ at: Int64, _ channels: [String: Int64] = [:]) -> SyncedPlaylists {
            var record = SyncedPlaylists()
            record.groups["g"] = .init(name: .init(value: name, at: at), channels: channels.mapValues { .init(value: .init(name: nil, addedAt: $0), at: $0) }, madeAt: 1)
            return record
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000), base = Int64(1_799_999_000_000)
        let deleted = record(nil, base + 20), added = record("G", base, ["a": base + 1, "b": base + 25]), renamed = record("Back", base + 30, ["a": base + 1])
        func merged(_ one: SyncedPlaylists, _ other: SyncedPlaylists) -> SyncedPlaylists { SyncedPlaylists.merged(one, other, now: now) }
        for all in [merged(merged(deleted, added), renamed), merged(merged(added, renamed), deleted), merged(merged(renamed, deleted), added)] {
            XCTAssertEqual(all.groups["g"]?.name?.value, "Back")
            XCTAssertEqual(all.groups["g"].map { Set($0.channels.keys) }, ["a", "b"])
        }
        XCTAssertTrue(merged(deleted, added).orderedGroups.isEmpty)
        // A channel taken out meanwhile stays out, before the deletion or after.
        for at in [base + 15, base + 25] {
            var taken = record("G", base)
            taken.groups["g"]?.channels["a"] = .init(value: nil, at: at)
            for all in [merged(merged(deleted, taken), renamed), merged(merged(taken, renamed), deleted), merged(merged(renamed, deleted), taken)] {
                XCTAssertNil(all.groups["g"]?.channels["a"]?.value)
            }
        }
    }

    /// What was saved before there were groups, and what a version before them
    /// makes of these.
    func testWhatWasSavedBeforeStillOpens() async throws {
        let store = makeStore(), id = try await add(store)
        store.setFavourite("broadcast.\(id).1", true)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(saved.data)) as? [String: Any])
        XCTAssertNil(old["groups"])
        XCTAssertNil((old["shared"] as? [String: Any])?["removedGroups"])
        old["groups"] = nil
        saved.data = try JSONSerialization.data(withJSONObject: old)
        XCTAssertEqual(makeStore().playlists.map(\.id), [id])
        XCTAssertEqual(makeStore().favourites.count, 1)
    }
}
