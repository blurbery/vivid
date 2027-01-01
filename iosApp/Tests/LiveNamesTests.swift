import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// The viewer's own names for a playlist's categories and channels: that
/// they're only ever for showing, how they're written and merged, and what the
/// store does with them. Two devices sharing them are in
/// `LivePlaylistCloudSyncTests`.
@MainActor
final class LiveNamesTests: XCTestCase {
    private typealias Choices = LiveSidebarChoices
    private typealias Synced = SyncedPlaylists

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func name(_ text: String, _ own: String) -> Choices.Name { .init(text: text, own: Choices.hash(of: own)) }

    private static func playlist(_ sidebar: Choices? = nil, at: Int64 = 1, server: String = "http://tv.example") -> Synced.Playlist {
        .init(login: .init(value: .init(server: server, username: "harbour", password: "tide-4417"), at: at), name: .init(value: "Mine", at: at), sidebar: sidebar)
    }

    // MARK: The store

    @MainActor private final class Saved {
        var data: [LiveScope: Data] = [:]
        var passwords: [String: String] = [:]
        var scope = LiveScope(server: "server", profile: "one")
        var edits = 0
        var library: [LiveChannel] = []
    }

    private let saved = Saved()
    private let service = StandInXtream()
    /// 31 December 2026, 7:30 pm in New York.
    private let now = Date(timeIntervalSince1970: 1_798_763_400)

    private func makeStore() -> LivePlaylistStore {
        let saved = saved, now = now
        return LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { saved.scope }, now: { now }, client: service.client, disk: LivePlaylistDiskCache(folder: nil),
            load: { saved.data[$0] }, save: { saved.data[$1] = $0 }, password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            }, removePassword: { saved.passwords[$0] = nil }, library: { saved.library }, edited: { saved.edits += 1 }
        ))
    }

    private func add(_ store: LivePlaylistStore, _ host: String = "tv.example") async throws -> String {
        try await store.add(.init(address: "http://" + host, username: "harbour", password: "tide-4417"), name: "Driftwood TV").id
    }

    private func rename(_ store: LivePlaylistStore, category: String, _ id: String, _ text: String, line: UInt = #line) throws {
        XCTAssertTrue(store.rename(try XCTUnwrap(store.renaming(.group(playlistID: id, groupID: category)), line: line), to: text), line: line)
    }

    private func rename(_ store: LivePlaylistStore, channel: String, _ text: String, line: UInt = #line) throws {
        XCTAssertTrue(store.rename(try XCTUnwrap(store.renaming(channel: channel), line: line), to: text), line: line)
    }

    private func signIn(_ store: LivePlaylistStore, _ id: String, _ host: String) async throws {
        try await store.signIn(id, .init(address: "http://" + host, username: "harbour", password: "tide-4417"))
    }

    private static let match = "Breakwater 03: Ironbark v Saltmarsh @ 31 Dec 07:00 PM ET"

    // MARK: Only for showing

    /// Hiding and pinning go by the playlist's own name, whatever it's shown
    /// as, and so does finding them again on another account.
    func testARenamedChannelIsStillThePlaylistsOwn() async throws {
        let store = makeStore(), id = try await add(store), one = "broadcast.\(id).1", section = LiveSection.playlist(id: id)
        store.setFavourite(one, true)
        try rename(store, channel: one, "Footy Night")
        XCTAssertEqual(store.broadcast(one)?.name, "Harbour One", "The channel keeps its own name")
        XCTAssertEqual(store.broadcasts(in: section).first?.name, "Harbour One")
        XCTAssertEqual(store.favourites.map(\.name), ["Harbour One"])
        let item = LivePlaylistGuideList(section, in: store)[0]
        XCTAssertEqual(item.name, "Footy Night")
        XCTAssertEqual(item.ownName, "Harbour One")
        XCTAssertEqual(LivePlaylistGuideList(.favourites, in: store)[0].name, "Footy Night")
        XCTAssertEqual(LivePlaylistGuideList(.group(playlistID: id, groupID: "2"), in: store)[0].name, "Footy Night")

        // A menu hides the one it opened on, which goes by the playlist's name.
        XCTAssertNil(store.hideChannel(one, named: item.name), "Given the wrong name, it isn't that channel")
        let undo = try XCTUnwrap(store.hideChannel(one, named: item.ownName))
        XCTAssertEqual(undo.name, "Footy Night", "The note says the viewer's")
        store.undo(undo)
        XCTAssertFalse(store.isHidden(one))

        // It plays after a new sign-in, where it's told by its own name.
        let list = store.broadcasts(in: section)
        try await signIn(store, id, "new.example")
        let streams = await store.streams(for: try XCTUnwrap(list.first))
        XCTAssertFalse(streams.isEmpty)
        XCTAssertEqual(store.name(of: list[0]), "Footy Night")

        // A heading has nothing to rename.
        service.channels[2]["name"] = "### X ###"
        await store.refresh(id)
        XCTAssertNil(store.renaming(channel: "broadcast.\(id).3"))
        XCTAssertNil(store.renaming(channel: "broadcast.\(id).99"))
        XCTAssertNil(store.renaming(section))
    }

    func testARenamedCategoryIsStillThePlaylistsOwn() async throws {
        let store = makeStore(), id = try await add(store), docks = LiveSection.group(playlistID: id, groupID: "3")
        let model = LiveSidebarModel(store: store)
        try rename(store, category: "3", id, "Match Night")
        XCTAssertEqual(store.groups(in: id).map(\.name), ["### NEWS ###", "UK| Sport", "Docks", "UK| Sport"])
        XCTAssertEqual(model.title(of: docks), "Match Night")
        let row = try XCTUnwrap(model.rows.first { $0.section == docks })
        XCTAssertEqual(row.unchangingTitle, "Docks")
        XCTAssertTrue(model.isStill(docks, row.unchangingTitle))
        XCTAssertEqual(store.hideCategory("3", in: id)?.name, "Match Night")
        XCTAssertTrue(store.pinCategory("3", in: id))
        XCTAssertEqual(model.rows.first(where: \.isPinned)?.title, "Match Night")
        XCTAssertEqual(model.editing.first?.categories.map(\.name), ["Match Night"])
        // Named while a menu is open, it's still the one the menu is for.
        try rename(store, category: "3", id, "Derby Day")
        XCTAssertTrue(model.isStill(docks, row.unchangingTitle))

        // On another account it's found by the playlist's name.
        try await signIn(store, id, "new.example")
        XCTAssertTrue(store.isPinned("3", in: id))
        XCTAssertEqual(model.rows.first(where: \.isPinned)?.title, "Derby Day")
        service.groups = #"[{"category_id":"3","category_name":"Derby Day"},{"category_id":"4","category_name":"UK| Sport"}]"#
        try await signIn(store, id, "third.example")
        XCTAssertFalse(store.isPinned("3", in: id), "The viewer's name for one isn't another's own")
        XCTAssertNil(store.viewerName(ofCategory: "3", in: id))
    }

    /// Guides that are matched by name, and the service's own, find a renamed
    /// channel.
    func testARenamedChannelKeepsItsGuide() async throws {
        let store = makeStore(), id = try await add(store), one = "broadcast.\(id).1"
        store.guide.show([one])
        for _ in 0..<400 where store.guide.knowledge(one) != .read { try await Task.sleep(for: .milliseconds(5)) }
        let before = store.guide.programmes(one, from: now, to: now + 3600), revision = store.guide.revision(one)
        XCTAssertFalse(before.isEmpty)
        try rename(store, channel: one, "Footy Night")
        XCTAssertEqual(store.guide.programmes(one, from: now, to: now + 3600), before, "The same programmes, and none of them named again")
        XCTAssertGreaterThan(store.guide.revision(one), revision, "The row is drawn again")
        await store.refresh(id)
        XCTAssertEqual(store.guide.programmes(one, from: now, to: now + 3600), before)
    }

    // MARK: Channels that carry a match

    func testAMatchIsStillReadUnderTheViewersName() async throws {
        service.channels[3]["name"] = Self.match
        let store = makeStore(), id = try await add(store), four = "broadcast.\(id).4"
        let before = try XCTUnwrap(store.guide.event(four))
        XCTAssertEqual(before.channel, "Breakwater 03")
        XCTAssertEqual(before.stage(at: now), .live)
        let renaming = try XCTUnwrap(store.renaming(channel: four))
        XCTAssertEqual(renaming.name, "Breakwater 03", "The box never starts with the match")
        XCTAssertEqual(renaming.ownName, "Breakwater 03")
        XCTAssertEqual(renaming.playlist, "Driftwood TV")
        XCTAssertTrue(store.rename(renaming, to: "Footy Night"))

        let event = try XCTUnwrap(store.guide.event(four))
        XCTAssertEqual(event.channel, "Footy Night")
        XCTAssertEqual([event.title, event.when], [before.title, before.when])
        XCTAssertEqual([event.start, event.ends], [before.start, before.ends])
        XCTAssertEqual(event.stage(at: now), .live)
        let programme = try XCTUnwrap(store.guide.programme(four, at: now))
        XCTAssertEqual(programme.eventChannel, "Footy Night")
        XCTAssertEqual(programme.title.title, "Ironbark v Saltmarsh")
        XCTAssertEqual(try XCTUnwrap(store.broadcast(four).flatMap(store.guide.named)).channel, "Breakwater 03", "Read by itself it's the playlist's")

        // Tomorrow's turns up by itself, and no match is still the viewer's.
        service.channels[3]["name"] = "Breakwater 03: Mariners v Tides @ 31 Dec 09:00 PM ET"
        await store.refresh(id)
        XCTAssertEqual(store.guide.event(four)?.title, "Mariners v Tides")
        XCTAssertEqual(store.guide.event(four)?.channel, "Footy Night")
        // Another account keeps it by the short name, whatever's on.
        try await signIn(store, id, "new.example")
        service.channels[3]["name"] = "Breakwater 03: NO EVENT"
        try await signIn(store, id, "third.example")
        XCTAssertEqual(store.viewerName(ofChannel: four), "Footy Night")
        XCTAssertEqual(store.guide.event(four)?.stage(at: now), LiveEvent.Stage.none)
        XCTAssertEqual(store.guide.event(four)?.channel, "Footy Night")
        // The same number for something else there is another channel.
        service.channels[3]["name"] = "Pitwall 01: Ironbark v Saltmarsh @ 31 Dec 07:00 PM ET"
        try await signIn(store, id, "fourth.example")
        XCTAssertNil(store.viewerName(ofChannel: four))
        XCTAssertEqual(store.guide.event(four)?.channel, "Pitwall 01")

        // Empty goes back to the short name, and so does typing it.
        for typed in ["", "  \n ", "Pitwall  01"] {
            try rename(store, channel: four, "Mine")
            try rename(store, channel: four, typed)
            XCTAssertNil(store.viewerName(ofChannel: four), typed)
            XCTAssertEqual(store.guide.event(four)?.channel, "Pitwall 01")
        }
    }

    // MARK: Typing

    func testWhatsTypedIsTidied() {
        func tidied(_ text: String) -> String { Choices.Name.tidied(text) }
        XCTAssertEqual(tidied("  Match \n\t Night  "), "Match Night")
        XCTAssertEqual(tidied("a\u{0}b\u{7}"), "ab")
        for empty in ["", " \n ", "\u{200B}\u{200D}", "\u{FEFF} "] { XCTAssertEqual(tidied(empty), "", empty.debugDescription) }
        XCTAssertEqual(tidied(String(repeating: "é", count: 80)).count, 60)
        XCTAssertEqual(tidied(String(repeating: "x", count: 59) + " y"), String(repeating: "x", count: 59))
        let family = tidied(String(repeating: "👨‍👩‍👧‍👦", count: 30))
        XCTAssertLessThanOrEqual(family.utf8.count, Choices.Name.mostBytes)
        XCTAssertTrue(family.allSatisfy { $0 == "👨‍👩‍👧‍👦" }, "Never half of one")
        XCTAssertEqual(tidied("مباراة الليلة"), "مباراة الليلة")
        XCTAssertEqual(tidied(tidied("a  b")), tidied("a  b"))
    }

    // MARK: Going back, and Reset Sidebar

    func testNamesAreKeptAndGoWithAReset() async throws {
        let store = makeStore(), id = try await add(store), one = "broadcast.\(id).1"
        XCTAssertFalse(store.isSidebarChanged(id))
        let edits = saved.edits
        try rename(store, channel: one, "")
        try rename(store, channel: one, "Harbour One")
        XCTAssertEqual(saved.edits, edits, "Nothing was renamed, so nothing is kept")
        try rename(store, channel: one, "Footy Night")
        try rename(store, category: "2", id, "Match Night")
        XCTAssertTrue(store.isSidebarChanged(id))
        XCTAssertEqual(store.categories(in: id).map(\.count), [nil, nil, nil, nil], "No two have one name now")

        let again = makeStore()
        await again.refresh(id)
        XCTAssertEqual(again.viewerName(ofChannel: one), "Footy Night")
        XCTAssertEqual(LiveSidebarModel(store: again).title(of: .group(playlistID: id, groupID: "2")), "Match Night")

        again.resetSidebar(id)
        XCTAssertNil(again.viewerName(ofChannel: one))
        XCTAssertNil(again.viewerName(ofCategory: "2", in: id))
        XCTAssertFalse(again.isSidebarChanged(id))
        // Its names go with a playlist.
        try rename(again, channel: one, "Footy Night")
        again.remove(id)
        XCTAssertFalse(try XCTUnwrap(saved.data[saved.scope].map { String(decoding: $0, as: UTF8.self) }).contains("Footy"))
    }

    /// The playlist can rename, drop or renumber one.
    func testTheViewersNameOutlivesARefresh() async throws {
        let store = makeStore(), id = try await add(store), one = "broadcast.\(id).1", two = "broadcast.\(id).2"
        store.setFavourite(two, true)
        try rename(store, channel: one, "Footy Night")
        try rename(store, channel: two, "The Other")
        service.channels[0]["name"] = "Harbour One HD"
        service.channels.remove(at: 1)
        await store.refresh(id)
        XCTAssertEqual(store.viewerName(ofChannel: one), "Footy Night")
        XCTAssertEqual(store.renaming(channel: one)?.ownName, "Harbour One HD")
        XCTAssertEqual(store.viewerName(ofChannel: two), "The Other", "A favourite that has left keeps its name")
        try rename(store, channel: one, "")
        XCTAssertNil(store.viewerName(ofChannel: one))
        XCTAssertEqual(store.renaming(channel: one)?.name, "Harbour One HD")
    }

    /// What was open when the account, the profile or the playlist went does
    /// nothing.
    func testASaveIsOnlyForWhatItOpenedOn() async throws {
        let store = makeStore(), id = try await add(store)
        let category = try XCTUnwrap(store.renaming(.group(playlistID: id, groupID: "2"))), channel = try XCTUnwrap(store.renaming(channel: "broadcast.\(id).1"))
        func assertNothing(_ why: String, line: UInt = #line) {
            let edits = saved.edits
            XCTAssertTrue(store.rename(category, to: "A"), why, line: line)
            XCTAssertTrue(store.rename(channel, to: "B"), why, line: line)
            XCTAssertEqual(saved.edits, edits, why, line: line)
        }
        let first = saved.scope, kept = saved.data[first]
        saved.scope = LiveScope(server: "server", profile: "two")
        saved.data[saved.scope] = kept
        assertNothing("Another profile's turn")
        saved.scope = first
        await store.refresh(id)
        try await signIn(store, id, "new.example")
        assertNothing("Another account")
        store.remove(id)
        assertNothing("It has gone")
    }

    // MARK: A to Z

    func testAToZGoesByTheNamesThatAreSeen() async throws {
        service.channels[3]["name"] = Self.match
        let store = makeStore(), id = try await add(store)
        store.setSort(.name, of: id)
        XCTAssertEqual(store.groups(in: id).map(\.id).filter { $0 != "1" }, ["3", "2", "4"])
        try rename(store, category: "3", id, "Zebra")
        XCTAssertEqual(store.groups(in: id).map(\.id).filter { $0 != "1" }, ["2", "4", "3"])
        store.setSort(.playlist, of: id)
        XCTAssertEqual(store.groups(in: id).map(\.id), ["1", "2", "3", "4"], "The playlist's own order is as it was")
        for stream in [5, 4, 1] { store.setFavourite("broadcast.\(id).\(stream)", true) }
        store.setFavouriteSort(.name)
        XCTAssertEqual(store.favourites.map(\.id), [4, 1, 5].map { "broadcast.\(id).\($0)" })
        try rename(store, channel: "broadcast.\(id).4", "Zebra")
        XCTAssertEqual(store.favourites.map(\.id), [1, 5, 4].map { "broadcast.\(id).\($0)" })
    }

    // MARK: Limits

    func testOnlySoManyNames() async throws {
        service.channels = (1...(Choices.nameLimit + 2)).map { ["stream_id": $0, "name": "Channel \($0)", "category_id": "2"] }
        let store = makeStore(), id = try await add(store)
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope])), choices = Choices()
        for stream in 1...Choices.nameLimit { choices.rename(channel: stream, Self.name("Mine \(stream)", "Channel \(stream)"), at: 5) }
        document.entries[0].sidebar = choices
        saved.data[saved.scope] = try JSONEncoder().encode(document)
        let full = makeStore()
        await full.refresh(id)
        let more = try XCTUnwrap(full.renaming(channel: "broadcast.\(id).\(Choices.nameLimit + 1)")), known = try XCTUnwrap(full.renaming(channel: "broadcast.\(id).1"))
        XCTAssertFalse(full.hasRoom(for: more))
        XCTAssertFalse(full.rename(more, to: "One Too Many"))
        XCTAssertNil(full.viewerName(ofChannel: "broadcast.\(id).\(Choices.nameLimit + 1)"))
        XCTAssertTrue(full.hasRoom(for: known), "One that's named can be changed")
        XCTAssertTrue(full.rename(known, to: "Changed"))
        XCTAssertEqual(full.viewerName(ofChannel: "broadcast.\(id).1"), "Changed")
        // Categories have room of their own, and taking one out makes some.
        XCTAssertTrue(full.hasRoom(for: try XCTUnwrap(full.renaming(.group(playlistID: id, groupID: "2")))))
        XCTAssertTrue(full.rename(known, to: ""))
        XCTAssertTrue(full.hasRoom(for: more))
    }

    /// The most they can come to, measured as they're written.
    func testNamesHaveALimitInBytes() throws {
        let long = String(repeating: "漢", count: 60)
        XCTAssertEqual(Choices.Name.tidied(long), long)
        for stream in [false, true] {
            var choices = Choices()
            for place in 0..<Choices.nameLimit {
                if stream { choices.rename(channel: 1_000_000 + place, Self.name(long, "a"), at: 1_800_000_000_000 + Int64(place)) } else {
                    choices.rename(category: String(1_000_000 + place), Self.name(long, "a"), at: 1_800_000_000_000 + Int64(place))
                }
            }
            XCTAssertTrue(Choices.isTooMuch(["a": choices]))
            XCTAssertFalse(Choices.canName([choices], isChannel: stream))
            XCTAssertTrue(Choices.canName([choices], isChannel: !stream))
            var playlists = ["a": choices]
            Choices.trim(&playlists)
            let kept = try XCTUnwrap(playlists["a"]), count = kept.channelNames.count + kept.categoryNames.count
            XCTAssertLessThanOrEqual(try Self.json(kept).utf8.count, Choices.nameBytes)
            XCTAssertGreaterThan(count, 180)
            XCTAssertEqual(stream ? kept.name(ofChannel: 1_000_499) : kept.name(ofCategory: "1000499"), long, "The latest stay")
            XCTAssertFalse(Choices.isTooMuch(playlists))
        }
        // Names like people give fit, all five hundred of them.
        var usual = Choices()
        for place in 0..<Choices.nameLimit { usual.rename(channel: 1_000_000 + place, Self.name("Match Night on the Coast", "a"), at: 1_800_000_000_000) }
        XCTAssertFalse(Choices.isTooMuch(["a": usual]))
        XCTAssertLessThan(try Self.json(usual).utf8.count, 40 * 1024)
    }

    // MARK: Two devices

    func testTheLaterNameWinsOneByOne() {
        let now = Date(timeIntervalSince1970: 1)
        func merged(_ lhs: Choices, _ rhs: Choices) -> Choices? {
            let left = Synced(playlists: ["a": Self.playlist(lhs)]), right = Synced(playlists: ["a": Self.playlist(rhs)])
            let one = Synced.merged(left, right, now: now)
            XCTAssertEqual(one, Synced.merged(right, left, now: now))
            XCTAssertEqual(one, Synced.merged(one, left, now: now))
            return one.playlists["a"]?.sidebar
        }
        var phone = Choices(), tv = Choices()
        phone.rename(category: "1", Self.name("Phone", "x"), at: 10)
        phone.rename(channel: 1, Self.name("Phone", "x"), at: 30)
        phone.rename(channel: 2, Self.name("Only Here", "y"), at: 5)
        phone.hide(channel: 9, "z", at: 3)
        tv.rename(category: "1", Self.name("TV", "x"), at: 20)
        tv.rename(channel: 1, Self.name("TV", "x"), at: 20)
        var met = merged(phone, tv)
        XCTAssertEqual(met?.name(ofCategory: "1"), "TV")
        XCTAssertEqual(met?.name(ofChannel: 1), "Phone")
        XCTAssertEqual(met?.name(ofChannel: 2), "Only Here")
        XCTAssertEqual(met?.hiddenChannels, [9])

        // Going back is a choice too, and isn't undone by the old name.
        var back = met ?? Choices()
        back.rename(channel: 1, nil, at: 40)
        met = merged(back, phone)
        XCTAssertNil(met?.name(ofChannel: 1))
        XCTAssertEqual(met?.channelNames[1]?.at, 40)
        // Nor is a reset, which one typed since outlives.
        back.reset(at: 50)
        phone.rename(channel: 3, Self.name("Since", "q"), at: 60)
        met = merged(back, phone)
        XCTAssertNil(met?.name(ofChannel: 2))
        XCTAssertNil(met?.name(ofCategory: "1"))
        XCTAssertEqual(met?.name(ofChannel: 3), "Since")
    }

    func testNamesLastAndNotesOfThemDont() {
        let chosen = Date(timeIntervalSince1970: 1_800_000_000), at = Synced.milliseconds(chosen)
        var choices = Choices()
        choices.reset(at: at)
        choices.rename(channel: 1, Self.name("Mine", "a"), at: at + 1)
        choices.rename(channel: 2, Self.name("Mine", "a"), at: at + 1)
        choices.rename(channel: 2, nil, at: at + 2)
        XCTAssertEqual(choices.latest, at + 2)
        let later = Synced.merged(Synced(playlists: ["a": Self.playlist(choices)]), Synced(), now: chosen + 366 * 24 * 3600)
        XCTAssertEqual(later.playlists["a"]?.sidebar, Choices(channelNames: [1: .init(value: Self.name("Mine", "a"), at: at + 1)]))
        // Past a removal that wasn't this device's they keep their order.
        var outlived = choices
        outlived.outlive(at + 100)
        outlived.drop(upTo: at + 100)
        XCTAssertEqual(outlived.name(ofChannel: 1), "Mine")
        XCTAssertNil(outlived.name(ofChannel: 2))
        XCTAssertEqual(outlived.channelNames.count, 2)
        choices.drop(upTo: at + 2)
        XCTAssertTrue(choices.isEmpty)
    }

    // MARK: The record

    /// What Vivid 1.51 does with an entry of the record, as it shipped: one it
    /// knows is read and written again without what it doesn't, and any other
    /// is kept as it came.
    private enum ShippedEntry: Codable {
        case playlists(SyncedPlaylists)
        case sidebars(SyncedSidebars)
        case unknown(SettingJSONValue)

        init(from decoder: Decoder) throws {
            if let playlists = try? SyncedPlaylists(from: decoder) {
                self = .playlists(playlists)
            } else if var sidebars = try? SyncedSidebars(from: decoder) {
                sidebars.playlists = sidebars.playlists.mapValues(\.withoutNames)
                self = .sidebars(sidebars)
            } else {
                self = .unknown(try SettingJSONValue(from: decoder))
            }
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .playlists(let playlists): try playlists.encode(to: encoder)
            case .sidebars(let sidebars): try sidebars.encode(to: encoder)
            case .unknown(let value): try value.encode(to: encoder)
            }
        }
    }

    private struct ShippedRecord: Codable {
        var v: Int
        var p: [String: ShippedEntry]
    }

    func testAnEarlierVersionKeepsTheNamesAsTheyCame() throws {
        var choices = Choices()
        choices.rename(category: "a/b \"c\"", Self.name("Ünï \"Night\"", "Docks"), at: 1_800_000_000_123)
        choices.rename(channel: 1_234_567, Self.name("試合 👨‍👩‍👧‍👦", "Breakwater 03"), at: 7)
        choices.rename(channel: 8, Self.name("Gone", "x"), at: 8)
        choices.rename(channel: 8, nil, at: 9)
        choices.namesClearedAt = 2
        choices.hide(channel: 5, "Tide", at: 6)
        var record = LivePlaylistsRecord()
        record.set(Synced(playlists: ["one": Self.playlist(choices)], owners: ["me"]), for: "name")
        XCTAssertEqual(Set(record.entries.keys), ["name", "name.sidebar", "name.names"])
        XCTAssertFalse(try Self.json(record.entries["name.sidebar"]).contains("Night"), "The entry it writes again has none of them")
        XCTAssertFalse(record.isReadable("name.names"))

        var shipped = try JSONDecoder().decode(ShippedRecord.self, from: Data(Self.json(record).utf8))
        guard case .unknown? = shipped.p["name.names"], case .sidebars(var sidebars)? = shipped.p["name.sidebar"] else { return XCTFail("It took one for the other") }
        sidebars.playlists["one"]?.hide(channel: 6, "Gull", at: 60)
        shipped.p["name.sidebar"] = .sidebars(sidebars)
        let after = try JSONDecoder().decode(LivePlaylistsRecord.self, from: Data(Self.json(shipped).utf8))
        XCTAssertEqual(after.entries["name.names"], record.entries["name.names"])
        choices.hide(channel: 6, "Gull", at: 60)
        XCTAssertEqual(after.playlists("name")?.playlists["one"]?.sidebar, choices)
    }

    func testARecordWithNamesBehaves() throws {
        // Someone who renames nothing has the record they had.
        var choices = Choices(), record = LivePlaylistsRecord()
        choices.hide(channel: 5, "Tide", at: 6)
        record.set(Synced(playlists: ["one": Self.playlist(choices)]), for: "name")
        XCTAssertEqual(Set(record.entries.keys), ["name", "name.sidebar"])
        XCTAssertFalse(try Self.json(choices).contains("\"m\""))
        // Names alone have only their own entry.
        var named = Choices()
        named.rename(channel: 1, Self.name("Mine", "x"), at: 5)
        record.set(Synced(playlists: ["one": Self.playlist(named)]), for: "name")
        XCTAssertEqual(Set(record.entries.keys), ["name", "name.names"])
        XCTAssertEqual(record.playlists("name")?.playlists["one"]?.sidebar, named)
        // A later version's are left alone.
        let later = #"{"k":"names","new":[1],"v":4}"#
        var other = try JSONDecoder().decode(LivePlaylistsRecord.self, from: Data(#"{"v":1,"p":{"name.names":\#(later)}}"#.utf8))
        other.set(Synced(playlists: ["one": Self.playlist(named)]), for: "name")
        other.apply([:], current: [], now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(try Self.json(other.entries["name.names"]), later)
        XCTAssertNil(other.playlists("name")?.playlists["one"]?.sidebar)
        // Nor are those beside another login taken for its own.
        var moved = record
        moved.entries["name"] = .playlists(Synced(playlists: ["one": Self.playlist(at: 9, server: "http://new")]))
        XCTAssertNil(moved.playlists("name")?.playlists["one"]?.sidebar)
        // What a removed playlist left goes, and with it its entry.
        record.entries["name"] = .playlists(Synced(playlists: ["one": .init(removedAt: 9)]))
        record.apply([:], current: [], now: Date(timeIntervalSince1970: 0.1))
        XCTAssertEqual(Array(record.entries.keys), ["name"])

        // With no room they stay behind, and the playlist's changes don't.
        func large(_ count: Int, _ name: String) -> LivePlaylistsRecord {
            var choices = Choices(), record = LivePlaylistsRecord(), playlist = Self.playlist()
            for stream in 0..<count { choices.rename(channel: stream, Self.name("Mine \(stream)", "x"), at: 5) }
            (playlist.sidebar, playlist.name) = (choices, .init(value: name, at: 9))
            record.set(Synced(playlists: ["one": playlist]), for: "name")
            return record
        }
        let before = large(3, "Mine"), limit = (try Self.json(before).utf8.count + 40) * 7 / 5 + 2
        let sent = try XCTUnwrap(try large(400, "Renamed").fitted(after: before, limit: limit))
        XCTAssertEqual(sent.record.entries["name.names"], before.entries["name.names"])
        XCTAssertEqual(sent.record.playlists("name")?.playlists["one"]?.name?.value, "Renamed")
    }

    func testDamagedNamesCostOnlyThemselves() throws {
        let damaged = #"{"n":{"1":[5,[3,"Mine"]],"2":[5,[3,"  "]],"3":[5,"x"],"4":[5]},"m":{"7":[5,[9,"Line\nbreak"]],"8":{}},"z":-4,"h":{"7":[5,9]}}"#
        XCTAssertEqual(try JSONDecoder().decode(Choices.self, from: Data(damaged.utf8)), Choices(
            channels: [7: .init(value: 9, at: 5)], categoryNames: ["1": .init(value: .init(text: "Mine", own: 3), at: 5), "4": .init(value: nil, at: 5)],
            channelNames: [7: .init(value: .init(text: "Line break", own: 9), at: 5)]))
    }
}
