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
        XCTAssertEqual(store.addGroup(named: "One more", with: one), .tooMany)
        XCTAssertEqual(store.channelGroups.count, LiveChannelGroup.limit)
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data))
        document.channelGroups[0].channels = (0..<LiveChannelGroup.channelLimit).map { .init(id: "broadcast.\(id).\(1_000 + $0)") }
        saved.data = try JSONEncoder().encode(document)
        XCTAssertEqual(makeStore().setInGroup(document.channelGroups[1].id, "broadcast.\(id).1", false), .done, "There's always a way to make room")
        XCTAssertEqual(makeStore().setInGroup(document.channelGroups[1].id, one, true), .tooMany)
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
