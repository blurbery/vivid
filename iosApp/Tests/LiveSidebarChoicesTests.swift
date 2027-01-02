import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// What's hidden on a playlist and the order of its categories: the rules by
/// themselves, how they're written, and what the store shows. Two devices
/// sharing them are in `LivePlaylistCloudSyncTests`.
@MainActor
final class LiveSidebarChoicesTests: XCTestCase {
    private typealias Choices = LiveSidebarChoices
    private typealias Synced = SyncedPlaylists

    private struct Random: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            return LiveHash.mix(state)
        }
    }

    private static func json(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func playlist(_ sidebar: Choices? = nil, at: Int64 = 1, server: String = "http://tv.example") -> Synced.Playlist {
        .init(login: .init(value: .init(server: server, username: "harbour", password: "tide-4417"), at: at), name: .init(value: "Mine", at: at), sidebar: sidebar)
    }

    // MARK: The record

    /// What Vivid 1.50 does with an entry of the record, exactly as it shipped.
    private enum ShippedEntry: Codable {
        case playlists(SyncedPlaylists)
        case unknown(SettingJSONValue)

        init(from decoder: Decoder) throws {
            if let playlists = try? SyncedPlaylists(from: decoder) { self = .playlists(playlists) } else { self = .unknown(try SettingJSONValue(from: decoder)) }
        }

        func encode(to encoder: Encoder) throws {
            switch self {
            case .playlists(let playlists): try playlists.encode(to: encoder)
            case .unknown(let value): try value.encode(to: encoder)
            }
        }
    }

    private struct ShippedRecord: Codable {
        var v: Int
        var p: [String: ShippedEntry]
    }

    func testAnEarlierVersionKeepsTheChoicesAsTheyCame() throws {
        var choices = Choices()
        choices.setAll(isHidden: true, at: 5)
        choices.set(category: "12", "Sport", isHidden: false, at: 6)
        choices.set(category: "a/b \"c\"", "Ünï", isHidden: true, at: 7)
        choices.hide(channel: 1_234_567, "Harbour One", at: 1_800_000_000_123)
        choices.show(channel: 3, at: 9)
        choices.channelsShownAt = 2
        choices.setOrder([.init(id: "12", name: "Sport", count: 1), .init(id: "0", name: "", count: 0)], at: 8)
        var record = LivePlaylistsRecord()
        record.set(Synced(playlists: ["one": Self.playlist(choices)], owners: ["me"], playlistOrder: .init(value: ["one"], at: 4)), for: "name")
        XCTAssertEqual(record.entries.count, 2)
        XCTAssertFalse(try Self.json(record.entries["name"]).contains("12"), "The playlists' own entry has none of it")

        // It opens the record, changes a playlist and saves everything.
        var shipped = try JSONDecoder().decode(ShippedRecord.self, from: Data(Self.json(record).utf8))
        guard case .playlists(var playlists)? = shipped.p["name"], case .unknown? = shipped.p["name.sidebar"] else { return XCTFail("It took one for the other") }
        XCTAssertEqual(playlists.playlists.count, 1)
        playlists.playlists["one"]?.name = .init(value: "Renamed", at: 50)
        shipped.p["name"] = .playlists(playlists)
        XCTAssertEqual(try Self.json(shipped.p["name.sidebar"]), try Self.json(record.entries["name.sidebar"]))
        let after = try JSONDecoder().decode(LivePlaylistsRecord.self, from: Data(Self.json(shipped).utf8))
        XCTAssertEqual(after.playlists("name")?.playlists["one"]?.sidebar, choices)
        XCTAssertEqual(after.playlists("name")?.playlists["one"]?.name?.value, "Renamed")
        XCTAssertEqual(after.playlists("name")?.playlistOrder?.value, ["one"])
    }

    /// Someone who has hidden nothing has the same record as before.
    func testNothingHiddenWritesNothingNew() throws {
        var record = LivePlaylistsRecord()
        let synced = Synced(playlists: ["one": Self.playlist()], owners: ["me"])
        record.set(synced, for: "name")
        XCTAssertEqual(record.entries, ["name": .playlists(synced)])
        XCTAssertEqual(try Self.json(record),
                       #"{"p":{"name":{"p":{"one":{"a":[1,{"password":"tide-4417","server":"http://tv.example","username":"harbour"}],"n":[1,"Mine"]}},"v":1,"w":["me"]}},"v":1}"#)
        XCTAssertEqual(try Self.json(LivePlaylistDocument.Entry(playlist: .init(id: "a", name: "n", server: URL(string: "http://tv.example")!, username: "u"))),
                       #"{"formats":[],"playlist":{"id":"a","name":"n","server":"http://tv.example","username":"u"}}"#)
    }

    func testALaterVersionsChoicesAreLeftAlone() throws {
        let entry = #"{"k":"sidebar","new":[1,2],"v":3}"#
        var record = try JSONDecoder().decode(LivePlaylistsRecord.self, from: Data(#"{"v":1,"p":{"name.sidebar":\#(entry)}}"#.utf8))
        var choices = Choices()
        choices.setAll(isHidden: true, at: 5)
        record.set(Synced(playlists: ["one": Self.playlist(choices)]), for: "name")
        record.apply([:], current: [], now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(try Self.json(record.entries["name.sidebar"]), entry)
        XCTAssertNil(record.playlists("name")?.playlists["one"]?.sidebar)
        XCTAssertFalse(record.isReadable("name.sidebar"))
        XCTAssertTrue(record.isReadable("name"))
    }

    /// One damaged choice doesn't take the others with it, and never the
    /// playlists it's saved with on the device.
    func testDamageCostsOnlyWhatsDamaged() throws {
        let damaged = #"{"a":"x","c":{"1":[5,3],"2":"no","3":[0,3]},"h":{"7":[5,9],"8":{}},"x":-4,"o":[5,{"i":["1"],"n":[]}]}"#
        let choices = try JSONDecoder().decode(Choices.self, from: Data(damaged.utf8))
        XCTAssertEqual(choices, Choices(categories: ["1": .init(value: .init(isHidden: true, name: 1), at: 5)], channels: [7: .init(value: 9, at: 5)]))
        let entry = #"{"formats":[],"playlist":{"id":"a","name":"n","server":"http://tv.example","username":"u"},"sidebar":[1]}"#
        XCTAssertEqual(try JSONDecoder().decode(LivePlaylistDocument.Entry.self, from: Data(entry.utf8)).playlist.id, "a")
    }

    /// The choices are the first to stay behind, whatever else has changed.
    func testARecordNeverGrowsTooLargeForThem() throws {
        func record(_ hidden: Int, name: String = "Mine") -> LivePlaylistsRecord {
            var choices = Choices(), record = LivePlaylistsRecord(), playlist = Self.playlist()
            for stream in 0..<hidden { choices.hide(channel: stream, "Channel \(stream)", at: 5) }
            playlist.sidebar = choices
            playlist.name = .init(value: name, at: 9)
            record.set(Synced(playlists: ["one": playlist]), for: "name")
            return record
        }
        // Two sevenths of the limit are never theirs.
        let before = record(10), limit = (try Self.json(before).utf8.count + 40) * 7 / 5 + 2
        let all = try XCTUnwrap(try record(11).fitted(after: record(10), limit: limit))
        XCTAssertEqual(all.record, record(11), "It fits")
        // The playlist's new name goes up without the new choices.
        let sent = try XCTUnwrap(try record(500, name: "Renamed").fitted(after: before, limit: limit))
        XCTAssertLessThanOrEqual(sent.data.count, limit)
        XCTAssertEqual(sent.record.playlists("name")?.playlists["one"]?.name?.value, "Renamed")
        XCTAssertEqual(sent.record.entries["name.sidebar"], before.entries["name.sidebar"])
        XCTAssertEqual(try record(500).fitted(after: before, limit: limit)?.record, before, "Nothing left to send")
        // And without any, rather than not at all.
        let long = try XCTUnwrap(try record(10, name: String(repeating: "x", count: 60)).fitted(after: before, limit: limit))
        XCTAssertNil(long.record.entries["name.sidebar"])
        XCTAssertNil(try record(0, name: String(repeating: "x", count: limit)).fitted(after: before, limit: limit))
    }

    /// An earlier version removes a playlist or a profile and leaves these.
    func testChoicesGoWithAPlaylistAnEarlierVersionRemoved() throws {
        let now = Date(timeIntervalSince1970: 0.1)
        var choices = Choices()
        choices.setAll(isHidden: true, at: 5)
        func left(_ playlists: Synced) -> LivePlaylistsRecord {
            var record = LivePlaylistsRecord()
            record.set(Synced(playlists: ["one": Self.playlist(choices)], playlistOrder: .init(value: ["one"], at: 5)), for: "name")
            record.entries["name"] = .playlists(playlists)
            return record
        }
        var removed = left(Synced(playlists: ["one": .init(removedAt: 9)]))
        removed.apply([:], current: [], now: now)
        XCTAssertEqual(Array(removed.entries.keys), ["name"])
        var reset = left(Synced(resetAt: 9))
        reset.apply([:], current: [], now: now)
        XCTAssertEqual(Array(reset.entries.keys), ["name"])
        // Added again since, it starts with nothing hidden.
        let again = left(Synced(playlists: ["one": Self.playlist(at: 12)], resetAt: 9))
        XCTAssertNil(Synced.merged(try XCTUnwrap(again.playlists("name")), Synced(), now: now).playlists["one"]?.sidebar)
        // This version clears them as it removes the profile.
        var record = LivePlaylistsRecord()
        record.set(Synced(playlists: ["one": Self.playlist(choices)], owners: ["me"]), for: "name")
        record.apply(["me": now], current: [], now: now)
        XCTAssertEqual(Array(record.entries.keys), ["name"])
    }

    // MARK: Merging

    func testLaterChoicesWinOverEarlierOnes() {
        var one = Choices(), other = Choices()
        one.set(category: "1", "A", isHidden: false, at: 3)
        one.set(category: "2", "B", isHidden: true, at: 5)
        one.set(category: "3", "C", isHidden: false, at: 8)
        other.setAll(isHidden: true, at: 5)
        for merged in [Choices.merged(one, other), Choices.merged(other, one)] {
            XCTAssertTrue(merged.hidesNew)
            XCTAssertTrue(merged.isHidden(category: "1"), "From before Hide All")
            XCTAssertNil(merged.categories["2"], "And from the same moment")
            XCTAssertFalse(merged.isHidden(category: "3"), "Turned on since")
            XCTAssertTrue(merged.isHidden(category: "new"))
        }
        one.hide(channel: 1, "a", at: 4)
        other.hide(channel: 2, "b", at: 4)
        XCTAssertEqual(Choices.merged(one, other).hiddenChannels, [1, 2], "Both are kept")
        other.showAllChannels(at: 6)
        other.hide(channel: 9, "c", at: 7)
        XCTAssertEqual(Choices.merged(one, other).hiddenChannels, [9])
    }

    /// The same whichever way round, and an old copy that comes back changes
    /// nothing, with playlists removed and joined and the limits in the way.
    func testMergingGivesTheSameWhicheverWayRound() throws {
        var random = Random(state: 11)
        let now = Date(timeIntervalSince1970: 0.02)
        func time() -> Int64 { Int64.random(in: 1...12, using: &random) }
        func choices() -> Choices? {
            guard Int.random(in: 0...4, using: &random) > 0 else { return nil }
            var choices = Choices()
            if Bool.random(using: &random) { choices.setAll(isHidden: Bool.random(using: &random), at: time()) }
            for id in ["1", "2", "3"] where Bool.random(using: &random) { choices.set(category: id, id, isHidden: Bool.random(using: &random), at: time()) }
            for stream in 1...3 where Bool.random(using: &random) {
                if Bool.random(using: &random) { choices.hide(channel: stream, "c", at: time()) } else { choices.show(channel: stream, at: time()) }
            }
            if Int.random(in: 0...3, using: &random) == 0 { choices.channelsShownAt = time() }
            for id in ["1", "2", "4"] where Bool.random(using: &random) {
                choices.pin(id, id, place: 1, at: time())
                if Bool.random(using: &random) { choices.unpin(id, saysShown: Bool.random(using: &random), at: time()) }
            }
            if Bool.random(using: &random) { choices.order = .init(value: Bool.random(using: &random) ? .init(ids: ["2", "1"], names: [4, 5]) : nil, at: time()) }
            return choices
        }
        func copy() -> Synced {
            var synced = Synced()
            for id in ["a", "b", "c"] where Int.random(in: 0...3, using: &random) > 0 {
                synced.playlists[id] = Self.playlist(choices(), at: time(), server: ["http://1", "http://2"].randomElement(using: &random)!)
                if Int.random(in: 0...3, using: &random) == 0 { synced.playlists[id]?.removedAt = time() }
            }
            if Bool.random(using: &random) { synced.playlistOrder = .init(value: ["a", "b", "c"].shuffled(using: &random), at: time()) }
            if Int.random(in: 0...6, using: &random) == 0 { synced.resetAt = time() }
            return synced
        }
        func written(_ synced: Synced) throws -> String {
            var record = LivePlaylistsRecord()
            record.set(synced, for: "name")
            return try Self.json(record)
        }
        continueAfterFailure = false
        for _ in 0..<3000 {
            let (a, b) = (copy(), copy()), one = Synced.merged(a, b, now: now)
            XCTAssertEqual(try written(one), try written(Synced.merged(b, a, now: now)))
            for copy in [one, a, b] { XCTAssertEqual(try written(Synced.merged(one, copy, now: now)), try written(one)) }
            var record = LivePlaylistsRecord()
            record.set(one, for: "name")
            let read = try JSONDecoder().decode(LivePlaylistsRecord.self, from: Data(Self.json(record).utf8))
            XCTAssertEqual(read, record)
            XCTAssertEqual(read.playlists("name")?.playlists, one.playlists)
        }
    }

    /// The latest stay, over every playlist, and the same ones on both sides.
    func testTheLimitHoldsWhenTwoDevicesMeet() {
        let now = Date(timeIntervalSince1970: 1)
        var one = Choices(), other = Choices()
        for stream in 0..<800 {
            one.hide(channel: stream, "a", at: Int64(1 + stream))
            other.hide(channel: stream, "b", at: Int64(400 + stream))
        }
        let left = Synced(playlists: ["a": Self.playlist(one), "b": Self.playlist(server: "http://other.example")])
        let right = Synced(playlists: ["a": Self.playlist(), "b": Self.playlist(other, server: "http://other.example")])
        let merged = Synced.merged(left, right, now: now)
        XCTAssertEqual(merged, Synced.merged(right, left, now: now))
        XCTAssertEqual(merged, Synced.merged(merged, left, now: now))
        let counts = ["a", "b"].map { merged.playlists[$0]?.sidebar?.hiddenChannels.count ?? 0 }
        XCTAssertEqual(counts.reduce(0, +), Choices.channelLimit)
        XCTAssertEqual(merged.playlists["b"]?.sidebar?.hiddenChannels.contains(799), true)
        XCTAssertEqual(merged.playlists["a"]?.sidebar?.hiddenChannels.contains(0), false)
    }

    /// A service's IDs can be any length, and Apple TV ends an app whose
    /// settings pass 1 MB.
    func testLongIDsHaveALimitToo() throws {
        var choices = Choices()
        for place in 0..<300 { choices.set(category: String(repeating: "x", count: 530) + String(place), "a", isHidden: true, at: Int64(1 + place)) }
        XCTAssertTrue(Choices.isTooMuch(["a": choices]))
        choices.setOrder((0..<300).map { LivePlaylistGroup(id: String(repeating: "y", count: 530) + String($0), name: "b", count: 1) }, at: 900)
        var playlists = ["a": choices]
        Choices.trim(&playlists)
        let kept = try XCTUnwrap(playlists["a"])
        XCTAssertLessThan(try Self.json(kept).utf8.count, Choices.categoryBytes + Choices.orderBytes)
        XCTAssertTrue(kept.isHidden(category: String(repeating: "x", count: 530) + "299"), "The latest stay")
        XCTAssertFalse(Choices.isTooMuch(playlists))
    }

    /// One more on a playlist never takes back what was hidden on another.
    func testAnEditWithNoRoomIsntMade() {
        var full = Choices(), other = Choices()
        for place in 0..<Choices.categoryLimit { full.set(category: String(place), "a", isHidden: true, at: Int64(1 + place)) }
        XCTAssertFalse(Choices.isTooMuch(["a": full]))
        other.set(category: "1", "b", isHidden: true, at: 9_000)
        XCTAssertTrue(Choices.isTooMuch(["a": full, "b": other]))
        // Hide All takes no room.
        other.setAll(isHidden: true, at: 9_001)
        XCTAssertFalse(Choices.isTooMuch(["a": full, "b": other]))
    }

    /// What only says that things are as they'd be anyway goes after a year.
    /// What's hidden doesn't.
    func testWhatWasShownAgainIsForgottenAfterAYear() {
        let chosen = Date(timeIntervalSince1970: 1_800_000_000), at = Synced.milliseconds(chosen)
        var shown = Choices(), hidden = Choices()
        shown.reset(at: at)
        shown.set(category: "1", "a", isHidden: false, at: at + 1)
        shown.show(channel: 1, at: at + 1)
        hidden.setAll(isHidden: true, at: at)
        hidden.set(category: "1", "a", isHidden: false, at: at + 1)
        hidden.hide(channel: 1, "a", at: at)
        let synced = Synced(playlists: ["a": Self.playlist(shown), "b": Self.playlist(hidden, server: "http://other.example")])
        let later = Synced.merged(synced, Synced(), now: chosen + 366 * 24 * 3600)
        XCTAssertNil(later.playlists["a"]?.sidebar)
        XCTAssertEqual(later.playlists["b"]?.sidebar, hidden)
        XCTAssertEqual(Synced.merged(synced, Synced(), now: chosen + 300 * 24 * 3600).playlists["a"]?.sidebar, shown)
    }

    // MARK: The lists

    /// Every list against the plain way of making it, and every channel's
    /// looked-up row against its real one.
    /// Dated again after a removal, what was chosen last still is.
    func testWhatCameLastStaysLastPastARemoval() {
        var unpinned = Choices()
        unpinned.set(category: "1", "Docks", isHidden: true, at: 100)
        unpinned.unpin("1", at: 200)
        var hidden = Choices()
        hidden.unpin("1", at: 100)
        hidden.setAll(isHidden: true, at: 200)
        for (name, choices, isHidden) in [("unpinned last", unpinned, false), ("hidden last", hidden, true)] {
            var choices = choices
            XCTAssertEqual(choices.isHidden(category: "1"), isHidden, name)
            choices.outlive(300)
            XCTAssertEqual(choices.isHidden(category: "1"), isHidden, name)
            choices.drop(upTo: 300)
            XCTAssertEqual(choices.isHidden(category: "1"), isHidden, name)
        }
        var later = unpinned
        later.outlive(50)
        XCTAssertEqual(later, unpinned, "Nothing to date again")
        // Nor does a year: taking it out is all that shows it.
        unpinned.forget(upTo: 1_000)
        XCTAssertFalse(unpinned.isHidden(category: "1"))
    }

    func testTheListAndItsLookupStayTogether() {
        var random = Random(state: 3)
        let groups = (0..<20).map { XtreamGroup(id: String($0), name: "Group \($0)") }
        let channels = (0..<900).map { stream in
            XtreamChannel(id: stream * 3, name: stream % 40 == 0 ? "### \(stream) ###" : "Channel \(stream)",
                          groupID: stream % 17 == 0 ? nil : String(Int.random(in: 0..<19, using: &random)), logoURL: nil, hasGuide: true)
        }
        let login = LivePlaylistLogin(server: URL(string: "http://tv.example")!, username: "harbour", password: "tide-4417")
        let contents = LivePlaylistContents(groups: groups, channels: channels, playlistID: "p", login: login, readAt: .distantPast)
        for round in 0..<40 {
            var choices = Choices()
            if round % 3 == 0 { choices.setAll(isHidden: true, at: 1) }
            for group in groups where Int.random(in: 0...3, using: &random) == 0 {
                choices.set(category: group.id, group.name, isHidden: round % 3 != 0, at: 2)
            }
            for channel in channels where Int.random(in: 0...9, using: &random) == 0 { choices.hide(channel: channel.id, channel.name, at: 2) }
            guard let filter = LiveSidebarFilter(contents, choices) else { return XCTFail("Something is hidden") }
            for group in [nil] + groups.map(\.id) {
                let whole = group.map { contents.byGroup[$0] ?? [] } ?? contents.channels
                let wanted = whole.filter { !choices.isHidden(channel: $0.streamID) && (group != nil || !($0.groupID.map(choices.isHidden(category:)) ?? false)) }
                let shown = filter.shown(in: group), list = shown?.channels ?? whole
                XCTAssertEqual(list, wanted)
                let places = LivePlaylistPlaces(playlistID: "p", contents: contents, groupID: group, shown: shown)
                let rows: [String: Int] = Dictionary(uniqueKeysWithValues: wanted.enumerated().map { ($0.element.id, $0.offset) })
                XCTAssertTrue(contents.channels.allSatisfy { places.place(of: $0.id) == rows[$0.id] })
            }
            for group in contents.groups {
                XCTAssertEqual(filter.counted(group).count, contents.byGroup[group.id]?.count { !choices.isHidden(channel: $0.streamID) && !$0.isHeading } ?? 0)
            }
        }
        XCTAssertNil(LiveSidebarFilter(contents, Choices(channels: [1: .init(value: 1, at: 1)])), "One that isn't in the list hides nothing")
    }

    // MARK: The store

    @MainActor private final class Saved {
        var data: [LiveScope: Data] = [:]
        var passwords: [String: String] = [:]
        var scope = LiveScope(server: "server", profile: "one")
        var edits = 0
    }

    private let saved = Saved()
    private let service = StandInXtream()

    private func makeStore() -> LivePlaylistStore {
        let saved = saved
        return LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { saved.scope }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, client: service.client, disk: LivePlaylistDiskCache(folder: nil),
            load: { saved.data[$0] }, save: { saved.data[$1] = $0 }, password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            }, removePassword: { saved.passwords[$0] = nil }, edited: { saved.edits += 1 }
        ))
    }

    private func add(_ store: LivePlaylistStore, _ user: String = "harbour", host: String = "tv.example") async throws -> String {
        try await store.add(.init(address: "http://" + host, username: user, password: "tide-4417")).id
    }

    /// Waits for a list, and for no longer than it could take.
    private func ready(_ store: LivePlaylistStore, _ id: String, line: UInt = #line) async throws {
        for _ in 0..<1000 where store.status(of: id) == .loading { try await Task.sleep(for: .milliseconds(5)) }
        guard store.status(of: id) == .ready else {
            XCTFail("\(store.status(of: id))", line: line)
            throw CancellationError()
        }
    }

    private func names(_ store: LivePlaylistStore, _ section: LiveSection) -> [String] { store.broadcasts(in: section).map(\.name) }

    /// Each channel is found where it's listed, and a hidden one nowhere.
    private func assertInStep(_ store: LivePlaylistStore, _ id: String, line: UInt = #line) {
        for section in [LiveSection.playlist(id: id)] + ["1", "2", "3", "4"].map({ .group(playlistID: id, groupID: $0) }) {
            let list = LivePlaylistGuideList(section, in: store)
            for row in list.indices { XCTAssertEqual(list.index(of: list[row].id), row, line: line) }
            XCTAssertEqual((1...6).filter { list.index(of: "broadcast.\(id).\($0)") != nil }.count, list.count, line: line)
        }
    }

    func testHidingACategoryAndUndoingIt() async throws {
        let store = makeStore(), id = try await add(store), sport = LiveSection.group(playlistID: id, groupID: "2")
        store.setFavourite("broadcast.\(id).1", true)
        let version = store.listVersion(of: id)
        store.choose(sport)
        let undo = try XCTUnwrap(store.hideCategory("2", in: id))
        XCTAssertEqual(undo.name, "UK| Sport")
        XCTAssertEqual(store.section, .group(playlistID: id, groupID: "3"), "The page goes to the next category")
        XCTAssertEqual(store.groups(in: id).map(\.id), ["1", "3", "4"])
        XCTAssertEqual(names(store, .playlist(id: id)), ["Lantern", "Tide", "Gull"])
        XCTAssertEqual(store.favourites.map(\.name), ["Harbour One"], "A favourite stays")
        XCTAssertNotNil(store.broadcast("broadcast.\(id).1"), "And plays")
        XCTAssertGreaterThan(store.listVersion(of: id), version, "The page draws its list again")
        XCTAssertEqual(store.categories(in: id).map(\.isHidden), [false, true, false, false])
        XCTAssertEqual(store.categories(in: id).map(\.count), [nil, 3, nil, 2], "Only two of a name are told apart")
        XCTAssertEqual(store.summary(of: id)?.channelCount, 6)
        assertInStep(store, id)
        let found = await store.search("harbour")
        XCTAssertEqual(found, [])

        // Remembered.
        let again = makeStore()
        XCTAssertEqual(again.categories(in: id), [])
        await again.refresh(id)
        XCTAssertEqual(again.groups(in: id).map(\.id), ["1", "3", "4"])

        store.undo(undo)
        XCTAssertEqual(store.section, sport)
        XCTAssertEqual(store.groups(in: id).count, 4)
        XCTAssertEqual(names(store, .playlist(id: id)).count, 6)
        assertInStep(store, id)
        // Another profile's turn isn't touched by it, though it has the same
        // playlist with the same category hidden.
        store.hideCategory("2", in: id)
        saved.data[LiveScope(server: "server", profile: "two")] = saved.data[saved.scope]
        saved.scope = LiveScope(server: "server", profile: "two")
        XCTAssertEqual(store.playlists.map(\.id), [id])
        await store.refresh(id)
        XCTAssertEqual(store.groups(in: id).count, 3)
        let edits = saved.edits
        store.undo(undo)
        XCTAssertEqual(saved.edits, edits)
        XCTAssertEqual(store.groups(in: id).count, 3)
    }

    func testHidingChannels() async throws {
        service.channels[2]["name"] = "### X ###"
        let store = makeStore(), id = try await add(store), docks = LiveSection.group(playlistID: id, groupID: "3")
        XCTAssertNil(store.hideChannel("broadcast.\(id).3"), "A heading")
        XCTAssertNil(store.hideChannel("broadcast.\(id).99"))
        XCTAssertFalse(store.isEverythingHidden(in: docks))
        let undo = try XCTUnwrap(store.hideChannel("broadcast.\(id).4"))
        store.hideChannel("broadcast.\(id).1")
        XCTAssertEqual(names(store, .playlist(id: id)), ["Harbour Two", "### X ###", "Tide", "Gull"])
        XCTAssertEqual(names(store, docks), [])
        XCTAssertTrue(store.isEverythingHidden(in: docks))
        XCTAssertFalse(store.isEverythingHidden(in: .group(playlistID: id, groupID: "1")), "That one was empty anyway")
        XCTAssertEqual(store.groups(in: id).map(\.count), [0, 1, 0, 2])
        XCTAssertEqual(store.hiddenChannels(in: id).map(\.name), ["Harbour One", "Lantern"])
        XCTAssertEqual(store.hiddenChannelCount(in: id), 2)
        assertInStep(store, id)
        store.undo(undo)
        XCTAssertEqual(names(store, docks), ["Lantern"])
        // An event channel is another name a day later, and still hidden.
        service.channels[0]["name"] = "Harbour One | Tide v Gull"
        await store.refresh(id)
        XCTAssertEqual(store.hiddenChannels(in: id).map(\.name), ["Harbour One | Tide v Gull"])
        assertInStep(store, id)
        store.showAllChannels(in: id)
        XCTAssertEqual(names(store, .playlist(id: id)).count, 6)
        XCTAssertEqual(store.hiddenChannelCount(in: id), 0)
    }

    func testOnlySoManyChannelsAreHidden() async throws {
        service.channels = (1...(LiveSidebarChoices.channelLimit + 5)).map { ["stream_id": $0, "name": "Channel \($0)", "category_id": "2"] }
        let store = makeStore(), id = try await add(store)
        var choices = LiveSidebarChoices()
        for stream in 1..<LiveSidebarChoices.channelLimit { choices.hide(channel: stream, "Channel \(stream)", at: 5) }
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        document.entries[0].sidebar = choices
        saved.data[saved.scope] = try JSONEncoder().encode(document)
        let again = makeStore()
        await again.refresh(id)
        XCTAssertTrue(again.canHideChannels)
        XCTAssertNotNil(again.hideChannel("broadcast.\(id).1000"))
        XCTAssertFalse(again.canHideChannels)
        XCTAssertNil(again.hideChannel("broadcast.\(id).1001"))
        XCTAssertEqual(names(again, .playlist(id: id)).count, 5)
        again.showChannel("broadcast.\(id).7")
        XCTAssertNotNil(again.hideChannel("broadcast.\(id).1001"))
    }

    /// With no room left, a category isn't hidden, and nothing hidden on
    /// another playlist comes back to make some.
    func testACategoryTooManyTakesNothingBackElsewhere() async throws {
        let store = makeStore(), first = try await add(store), second = try await add(store, "sunset")
        var choices = LiveSidebarChoices()
        for place in 0..<LiveSidebarChoices.categoryLimit { choices.set(category: "x\(place)", "Old", isHidden: true, at: Int64(5 + place)) }
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        document.entries[0].sidebar = choices
        saved.data[saved.scope] = try JSONEncoder().encode(document)
        let again = makeStore()
        await again.refresh(second)
        XCTAssertNil(again.hideCategory("2", in: second))
        XCTAssertEqual(again.categories(in: second).filter(\.isHidden).count, 0)
        document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        XCTAssertEqual(document.entries.first { $0.playlist.id == first }?.sidebar, choices)
        again.setAllCategories(in: second, areHidden: true)
        XCTAssertTrue(again.hidesNewCategories(in: second))
    }

    /// New categories are shown, but after Hide All they aren't.
    func testCategoriesTheServiceAddsLater() async throws {
        let store = makeStore(), id = try await add(store)
        let usual = [("1", "### NEWS ###"), ("2", "UK| Sport"), ("3", "Docks"), ("4", "UK| Sport")]
        func serve(_ groups: [(String, String)]) async {
            service.groups = "[" + groups.map { #"{"category_id":"\#($0.0)","category_name":"\#($0.1)"}"# }.joined(separator: ",") + "]"
            await store.refresh(id)
        }
        store.setCategory("3", in: id, isHidden: true)
        await serve([("9", "New")] + usual)
        XCTAssertEqual(store.groups(in: id).map(\.id), ["9", "1", "2", "4"])
        store.setAllCategories(in: id, areHidden: true)
        XCTAssertEqual(store.groups(in: id), [])
        XCTAssertTrue(store.hidesNewCategories(in: id))
        XCTAssertTrue(store.isEverythingHidden(in: .playlist(id: id)))
        store.setCategory("4", in: id, isHidden: false)
        // Renamed, it's the same one. Gone and back, too.
        await serve([("9", "New"), ("10", "Newer"), ("2", "UK| Sport")])
        XCTAssertEqual(store.groups(in: id).map(\.id), [])
        await serve([("9", "New"), ("10", "Newer"), ("4", "Coast")])
        XCTAssertEqual(store.groups(in: id).map(\.name), ["Coast"])
        // Channels with no category left in the list are in Vivid's own, which
        // is hidden as any new one is.
        XCTAssertEqual(names(store, .playlist(id: id)), ["Tide", "Gull"])
        XCTAssertEqual(store.categories(in: id).last.map { [$0.id, $0.name] }, [LivePlaylistGroup.otherID, LivePlaylistGroup.otherName])
        XCTAssertEqual(names(store, .group(playlistID: id, groupID: LivePlaylistGroup.otherID)), ["Harbour One", "Harbour Two", "## X ##", "Lantern"])
        assertInStep(store, id)
        store.setAllCategories(in: id, areHidden: false)
        await serve([("11", "Newest")] + usual)
        XCTAssertEqual(store.groups(in: id).map(\.id), ["11", "1", "2", "3", "4"])
        let edits = saved.edits
        store.setAllCategories(in: id, areHidden: false)
        XCTAssertEqual(saved.edits, edits, "Nothing to show, so nothing to say")
    }

    func testTheViewersOwnOrder() async throws {
        let store = makeStore(), model = LiveSidebarModel(store: store), id = try await add(store), other = try await add(store, "harbour2")
        func order(_ id: String) -> [String] { store.groups(in: id).map(\.id) }
        XCTAssertEqual(model.sorts, [.playlist, .name])
        let azOrder = ["1", "3", "2", "4"]
        model.setSort(.name)
        XCTAssertEqual(order(id), azOrder)
        store.moveCategoryToTop("4", in: id)
        XCTAssertEqual(order(id), ["4", "1", "3", "2"], "What was on screen, with one row moved")
        XCTAssertEqual(model.sort, .custom)
        XCTAssertEqual(order(other), azOrder, "The other playlist's rows stay where they were")
        XCTAssertEqual(model.sorts, [.playlist, .name, .custom])
        // An earlier version has to be able to open what's saved.
        let text = String(decoding: try XCTUnwrap(saved.data[saved.scope]), as: UTF8.self)
        XCTAssertFalse(text.contains(#""custom""#))

        // Another sort never loses it, and Edit Sidebar still opens in it.
        model.stepSort()
        XCTAssertEqual(model.sort, .playlist)
        XCTAssertEqual(order(id), ["1", "2", "3", "4"])
        XCTAssertEqual(model.editing[0].categories.map(\.id), ["4", "1", "3", "2"])
        store.setCategory("1", in: id, isHidden: true)
        XCTAssertEqual(model.sort, .playlist, "Hiding isn't moving")
        store.placeCategory("4", in: id, at: 0)
        XCTAssertEqual(model.sort, .playlist, "Nor is letting go where it was")
        store.placeCategory("2", in: id, at: 1)
        XCTAssertEqual(model.sort, .custom)
        XCTAssertEqual(store.categories(in: id).map(\.id), ["4", "2", "1", "3"])
        XCTAssertEqual(order(id), ["4", "2", "3"])
        // A step goes past what's hidden.
        model.move(.group(playlistID: id, groupID: "3"), by: -1)
        XCTAssertEqual(order(id), ["4", "3", "2"])
        model.move(.group(playlistID: id, groupID: "3"), by: -1)
        XCTAssertFalse(model.canMove(.group(playlistID: id, groupID: "3"), by: -1))
        model.move(.group(playlistID: id, groupID: "3"), by: 2)
        XCTAssertEqual(order(id), ["4", "2", "3"])

        // One the service adds goes last, and one that's back where it was.
        service.groups = #"[{"category_id":"9","category_name":"New"},{"category_id":"3","category_name":"Docks"},{"category_id":"4","category_name":"UK| Sport"}]"#
        await store.refresh(id)
        XCTAssertEqual(order(id), ["4", "3", "9", LivePlaylistGroup.otherID])
        store.moveCategoryToTop("9", in: id)
        service.groups = nil
        await store.refresh(id)
        XCTAssertEqual(order(id), ["4", "2", "3"])

        XCTAssertTrue(store.isSidebarChanged(id))
        store.resetSidebar(id)
        XCTAssertEqual(order(id), ["1", "2", "3", "4"])
        XCTAssertFalse(store.isSidebarChanged(id))
        XCTAssertEqual(order(other), azOrder)
        store.resetSidebar(other)
        XCTAssertEqual(model.sort, .playlist)
        XCTAssertEqual(model.sorts, [.playlist, .name])

        model.move(.playlist(id: other), by: -1)
        XCTAssertEqual(store.playlists.map(\.id), [other, id])
        XCTAssertFalse(model.canMove(.playlist(id: other), by: -1))
        XCTAssertEqual(makeStore().playlists.map(\.id), [other, id])
    }

    /// A playlist that isn't here yet as another is put in the viewer's own
    /// order keeps the A to Z it was in, once it is.
    func testAPlaylistStillLoadingKeepsItsAToZ() async throws {
        let first = makeStore(), id = try await add(first), other = try await add(first, "harbour2")
        for playlist in [id, other] { first.setSort(.name, of: playlist) }
        let store = makeStore()
        store.open(id)
        try await ready(store, id)
        XCTAssertNotEqual(store.status(of: other), .ready)
        store.moveCategoryToTop("4", in: id)
        XCTAssertEqual(store.groups(in: id).map(\.id), ["4", "1", "3", "2"])
        store.open(other)
        try await ready(store, other)
        XCTAssertEqual(store.sort(of: other), .custom)
        XCTAssertEqual(store.groups(in: other).map(\.id), ["1", "3", "2", "4"])
        // It's an order of its own now, which the other devices get too.
        let saved = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        XCTAssertEqual(saved.entries.first { $0.playlist.id == other }?.sidebar?.order?.value?.ids, ["1", "3", "2", "4"])
    }

    /// Meeting another iCloud account that was reset, the order the playlists
    /// are in goes with them.
    func testTheOrderOfPlaylistsOutlivesAReset() async throws {
        let store = makeStore(), id = try await add(store), other = try await add(store, "harbour2")
        store.placePlaylist(other, at: 0)
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        let reset = Synced.milliseconds(Date(timeIntervalSince1970: 1_900_000_000)), record = Synced(resetAt: reset)
        let synced = document.synced(with: record, keepsEverything: true) { [saved] in saved.passwords[$0] }
        let met = Synced.merged(record, synced, now: Date(timeIntervalSince1970: 1_900_000_100))
        XCTAssertEqual(met.playlists.values.count { $0.isHere }, 2)
        XCTAssertEqual(met.playlistOrder?.value, document.entries.map { $0.sharedID ?? $0.playlist.id })
        XCTAssertEqual(document.entries.map(\.playlist.id), [other, id])
    }

    /// One that's removed and added again goes to the end, and not back to
    /// where it had been put.
    func testARemovedPlaylistLeavesItsPlace() {
        let now = Date(timeIntervalSince1970: 1), order = Synced.Dated(value: ["b", "a"], at: 5)
        let both = Synced(playlists: ["a": Self.playlist(server: "http://a"), "b": Self.playlist(server: "http://b")], playlistOrder: order)
        XCTAssertEqual(Synced.merged(both, both, now: now).playlistOrder?.value, ["b", "a"])
        var gone = both
        gone.playlists["b"] = .init(removedAt: 9)
        let met = Synced.merged(both, gone, now: now)
        XCTAssertEqual(met.playlistOrder?.value, ["a"])
        XCTAssertEqual(Synced.merged(met, both, now: now), met)
    }

    /// Another device hears of Custom Order for a playlist that has no order of
    /// its own, and leaves it in the A to Z it was in there too.
    func testCustomOrderFromElsewhereKeepsTheAToZ() async throws {
        let store = makeStore(), id = try await add(store)
        store.setSort(.name, of: id)
        var here = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        var record = here.synced(with: nil, keepsEverything: false) { [saved] in saved.passwords[$0] }
        let shared = try XCTUnwrap(record.playlists.keys.first)
        record.playlists[shared]?.sort = .init(value: "custom", at: 1_900_000_000_000)
        _ = here.take(record, mine: here.synced(with: nil, keepsEverything: false) { [saved] in saved.passwords[$0] }, isPlaying: { _ in false }, password: { [saved] in saved.passwords[$0] }, savePassword: { _, _ in true })
        XCTAssertEqual(here.entries[0].isCustomOrder, true)
        XCTAssertEqual(here.entries[0].sort, .name)
    }

    /// Undo is for the account the channel was hidden on. Another that has
    /// taken its place can have the same number hidden.
    func testUndoIsOnlyForTheAccountItWasHiddenOn() async throws {
        let store = makeStore(), id = try await add(store), channel = "broadcast.\(id).4"
        let undo = try XCTUnwrap(store.hideChannel(channel)), category = try XCTUnwrap(store.hideCategory("2", in: id))
        try await store.signIn(id, .init(address: "http://tv.example", username: "sunset", password: "tide-4417"))
        XCTAssertTrue(store.isHidden(channel), "The same name there, so it's still hidden")
        store.undo(undo)
        store.undo(category)
        XCTAssertTrue(store.isHidden(channel))
        XCTAssertEqual(store.groups(in: id).map(\.id), ["1", "3", "4"])
        store.undo(try XCTUnwrap(store.hideChannel(channel)))
        XCTAssertFalse(store.isHidden(channel))
    }

    /// Resetting one playlist ends the A to Z it was left in when another was
    /// put in an order of its own.
    func testResetEndsTheAToZBehindAnothersOrder() async throws {
        let store = makeStore(), id = try await add(store), other = try await add(store, "harbour2")
        store.moveCategoryToTop("4", in: id)
        for sort in [LiveSidebarSort.name, .custom] { for playlist in [id, other] { store.setSort(sort, of: playlist) } }
        XCTAssertEqual(store.groups(in: other).map(\.id), ["1", "3", "2", "4"])
        XCTAssertTrue(store.isSidebarChanged(other))
        store.resetSidebar(other)
        XCTAssertEqual(store.groups(in: other).map(\.id), ["1", "2", "3", "4"])
        XCTAssertFalse(store.isSidebarChanged(other))
        XCTAssertEqual(store.groups(in: id).map(\.id), ["4", "1", "2", "3"], "The other's own order stays")
    }

    /// A menu that was open as its number became another channel's.
    func testOnlyTheChannelThatWasPressedIsHidden() async throws {
        let store = makeStore(), id = try await add(store), channel = "broadcast.\(id).4"
        XCTAssertNil(store.hideChannel(channel, named: "Something Else"))
        XCTAssertFalse(store.isHidden(channel))
        XCTAssertNotNil(store.hideChannel(channel, named: "Lantern"))
    }

    // MARK: Accounts

    /// What was hidden on one account never reaches another that has taken its
    /// place, whichever device is heard from first.
    func testChoicesStayWithTheirAccount() {
        let now = Date(timeIntervalSince1970: 1)
        var old = Choices(), new = Choices()
        old.hide(channel: 1, "Old One", at: 20)
        new.hide(channel: 2, "New Two", at: 10)
        let here = Synced(playlists: ["p": Self.playlist(new, at: 15, server: "http://new")])
        let there = Synced(playlists: ["p": Self.playlist(old, at: 5, server: "http://old")])
        for met in [Synced.merged(here, there, now: now), Synced.merged(there, here, now: now)] {
            XCTAssertEqual(met.playlists["p"]?.sidebar?.hiddenChannels, [2])
            XCTAssertEqual(Synced.merged(met, there, now: now), met)
        }
        // A new password is the same account.
        var changed = Self.playlist(new, at: 15)
        changed.login?.value?.password = "another"
        let same = Synced.merged(Synced(playlists: ["p": changed]), Synced(playlists: ["p": Self.playlist(old, at: 5)]), now: now)
        XCTAssertEqual(same.playlists["p"]?.sidebar?.hiddenChannels, [1, 2])
    }

    /// Vivid 1.50 can sign a playlist in to another account and leave what was
    /// hidden on the last one beside it in the record.
    func testChoicesLeftBesideAnotherLoginArentTaken() throws {
        var choices = Choices()
        choices.hide(channel: 7, "Old Seven", at: 5)
        var record = LivePlaylistsRecord()
        record.set(Synced(playlists: ["p": Self.playlist(choices, server: "http://old")]), for: "name")
        let read = try JSONDecoder().decode(LivePlaylistsRecord.self, from: Data(Self.json(record).utf8))
        XCTAssertEqual(read.playlists("name")?.playlists["p"]?.sidebar, choices)
        record.entries["name"] = .playlists(Synced(playlists: ["p": Self.playlist(at: 9, server: "http://new")]))
        XCTAssertNotNil(record.playlists("name")?.playlists["p"])
        XCTAssertNil(record.playlists("name")?.playlists["p"]?.sidebar)
    }

    /// Hide All that another device has made Show All meanwhile does nothing.
    func testHideAllIsOnlyWhatWasPressed() async throws {
        let store = makeStore(), id = try await add(store), model = LiveSidebarModel(store: store)
        store.setCategory("2", in: id, isHidden: true)
        model.toggleAll(in: id, showsAll: false)
        XCTAssertEqual(store.groups(in: id).count, 3)
        model.toggleAll(in: id, showsAll: true)
        XCTAssertEqual(store.groups(in: id).count, 4)
    }

    /// Nor does what's hidden on a new account go out under the old login while
    /// the new one's password can't be read.
    func testChoicesWaitForTheirLogin() async throws {
        let store = makeStore(), id = try await add(store)
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        let record = document.synced(with: nil, keepsEverything: false) { [saved] in saved.passwords[$0] }
        let shared = try XCTUnwrap(record.playlists.keys.first)
        let place = try XCTUnwrap(document.entries.firstIndex { $0.playlist.id == id })
        document.entries[place].sharedID = shared
        document.entries[place].isShared = true
        document.entries[place].playlist.username = "sunset"
        document.edited(id, .login, now: Date(timeIntervalSince1970: 1_800_000_100))
        XCTAssertTrue(document.editSidebar(id, now: Date(timeIntervalSince1970: 1_800_000_200)) { $0.hide(channel: 1, "Harbour One", at: $1) })
        var refused = document
        XCTAssertNil(refused.synced(with: record, keepsEverything: false) { _ in throw CancellationError() }.playlists[shared]?.sidebar)
        XCTAssertEqual(document.synced(with: record, keepsEverything: false) { _ in "tide-4417" }.playlists[shared]?.sidebar?.hiddenChannels, [1])
    }

    /// Two devices that added the same playlist pinned much the same: counted
    /// once they're one, there's room for them all.
    func testJoinedPlaylistsAreCountedOnce() {
        var one = Choices(), other = Choices()
        for place in 0...50 { one.pin("c\(place)", "c", place: place + 1, at: Int64(10 + place)) }
        for place in 1...50 { other.pin("c\(place)", "c", place: place, at: Int64(100 + place)) }
        let met = Synced.merged(Synced(playlists: ["a": Self.playlist(one)]), Synced(playlists: ["b": Self.playlist(other)]), now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(met.playlists.count, 1)
        XCTAssertEqual(met.playlists["a"]?.sidebar?.pins.values.count { $0.value != nil }, 51)
    }

    /// Hide All, and one category taken out of the pins, on an account whose
    /// numbers mean other things: it isn't shown for that, and nothing is left
    /// hidden that the viewer never hid.
    func testWhatAnUnpinShowsIsCheckedOnAnotherAccount() {
        for saysShown in [true, false] {
            var choices = Choices()
            choices.pin("1", "Docks", place: 1, at: 10)
            choices.setAll(isHidden: true, at: 20)
            choices.unpin("1", saysShown: saysShown, at: 30)
            XCTAssertFalse(choices.isHidden(category: "1"))
            var same = choices
            same.check([.init(id: "1", name: "Docks", count: 1), .init(id: "2", name: "Sport", count: 1)], at: 40)
            if saysShown { XCTAssertTrue(same.hidesNew && !same.isHidden(category: "1")) }
            same.setAll(isHidden: true, at: 41)
            same.pin("1", "Docks", place: 1, at: 42)
            same.unpin("1", saysShown: saysShown, at: 43)
            choices.check([.init(id: "1", name: "Something Else", count: 1)], at: 40)
            XCTAssertFalse(choices.hidesNew, "With none left showing, all of them do")
            // With one that's still the same, the rest stay hidden.
            same.set(category: "2", "Sport", isHidden: false, at: 50)
            same.check([.init(id: "1", name: "Something Else", count: 1), .init(id: "2", name: "Sport", count: 1)], at: 60)
            XCTAssertTrue(same.hidesNew && !same.isHidden(category: "2"))
            XCTAssertTrue(same.isHidden(category: "1"))
        }
    }

    /// Taken out after Hide All, a category still shows however many others
    /// come and go.
    func testTakingOutManyPinsHidesNoneOfThem() {
        for saysShown in [true, false] {
            var choices = Choices()
            for place in 0..<Choices.categoryLimit + 5 {
                let id = "c\(place)"
                if place < 2 { choices.set(category: id, id, isHidden: true, at: 1) }
                choices.pin(id, id, place: 1, at: Int64(2 * place + 10))
                choices.unpin(id, saysShown: saysShown && place < 2, at: Int64(2 * place + 11))
            }
            var trimmed = ["p": choices]
            Choices.trim(&trimmed)
            for id in ["c0", "c1"] { XCTAssertEqual(trimmed["p"]?.isHidden(category: id), false, id) }
        }
    }

    /// Pins taken out after Hide All are kept within a limit too, however long
    /// a service's IDs are.
    func testPinsTakenOutAreKeptWithinALimit() throws {
        var choices = Choices()
        choices.setAll(isHidden: true, at: 1)
        var refused = false
        for place in 0..<100 where !refused {
            let id = String(repeating: "x", count: 16_000) + String(place)
            var next = choices
            next.pin(id, "x", place: 1, at: Int64(10 + 2 * place))
            next.unpin(id, saysShown: false, at: Int64(11 + 2 * place))
            if Choices.isTooMuch(["p": next]) { refused = true } else { choices = next }
        }
        XCTAssertTrue(refused)
        XCTAssertLessThan(choices.pins.keys.reduce(0) { $0 + $1.utf8.count }, 200_000)
        // What was accepted is all still there, and still shown.
        var trimmed = ["p": choices]
        Choices.trim(&trimmed)
        XCTAssertEqual(trimmed["p"], choices)
        XCTAssertFalse(choices.pins.isEmpty)
    }

    /// A menu is for the category it opened on.
    func testAMenuIsForTheCategoryItOpenedOn() async throws {
        let store = makeStore(), id = try await add(store), model = LiveSidebarModel(store: store), sport = LiveSection.group(playlistID: id, groupID: "2")
        let title = model.title(of: sport)
        XCTAssertFalse(title.isEmpty)
        XCTAssertTrue(model.isStill(sport, title))
        XCTAssertFalse(model.isStill(sport, "Something Else"))
        XCTAssertTrue(model.isStill(.playlist(id: id), "Renamed"), "A playlist is itself, whatever it's called")
    }

    // MARK: Pinned

    /// An open category that's pinned stays open, as Hide All leaves it.
    func testHideAllLeavesAPinnedCategoryOpen() async throws {
        let store = makeStore(), id = try await add(store), open = LiveSection.group(playlistID: id, groupID: "3")
        store.pinCategory("3", in: id)
        store.choose(open)
        store.setAllCategories(in: id, areHidden: true)
        XCTAssertEqual(store.section, open)
        store.unpinCategory("3", in: id)
        store.setAllCategories(in: id, areHidden: true)
        XCTAssertEqual(store.section, .playlist(id: id))
    }

    /// Under Favourites whatever the list does, in the viewer's order, and
    /// back in its place once it's unpinned.
    func testPinnedCategoriesStayAtTheTop() async throws {
        let store = makeStore(), model = LiveSidebarModel(store: store), id = try await add(store)
        let sport = LiveSection.group(playlistID: id, groupID: "2"), docks = LiveSection.group(playlistID: id, groupID: "3")
        func pinned() -> [String] { model.rows.filter(\.isPinned).map(\.title) }
        model.pin(docks)
        model.pin(sport)
        model.pin(docks)
        XCTAssertEqual(pinned(), ["Docks", "UK| Sport"])
        XCTAssertEqual(model.rows[2].id, .section(docks), "Straight after Favourites")
        XCTAssertEqual(store.groups(in: id).map(\.id), ["1", "4"])
        XCTAssertEqual(store.categories(in: id).map(\.id), ["1", "4"])
        assertInStep(store, id)
        // Neither Sort nor Hide All touches them, and their channels are
        // still in the playlist's own list.
        model.setSort(.name)
        store.setAllCategories(in: id, areHidden: true)
        XCTAssertEqual(pinned(), ["Docks", "UK| Sport"])
        XCTAssertEqual(store.groups(in: id), [])
        XCTAssertFalse(names(store, .playlist(id: id)).isEmpty)
        XCTAssertFalse(store.isEverythingHidden(in: .playlist(id: id)))
        XCTAssertNil(store.hideCategory("3", in: id))
        // Another device opens it as it was.
        XCTAssertEqual(LiveSidebarModel(store: makeStore()).rows.filter(\.isPinned).count, 0, "Its list hasn't been read")
        let again = makeStore()
        await again.refresh(id)
        XCTAssertEqual(again.pins.map(\.group.id), ["3", "2"])
        // Unpinned, it shows, even after Hide All.
        model.unpin(docks)
        XCTAssertEqual(store.groups(in: id).map(\.id), ["3"])
        XCTAssertTrue(store.isSidebarChanged(id))
        store.resetSidebar(id)
        XCTAssertEqual(pinned(), [])
        XCTAssertEqual(store.groups(in: id).map(\.id), ["1", "2", "3", "4"])
        XCTAssertFalse(store.isSidebarChanged(id))
    }

    func testMovingPinnedCategories() async throws {
        let store = makeStore(), model = LiveSidebarModel(store: store), id = try await add(store), other = try await add(store, "harbour2")
        for (playlist, group) in [(id, "2"), (other, "2"), (id, "3"), (id, "1")] { XCTAssertTrue(store.pinCategory(group, in: playlist)) }
        func pins() -> [String] { store.pins.map { ($0.playlistID == id ? "a" : "b") + $0.group.id } }
        XCTAssertEqual(pins(), ["a2", "b2", "a3", "a1"])
        // Two with one name say which playlist they're from.
        XCTAssertEqual(model.rows.filter(\.isPinned).map { $0.playlist != nil }, [true, true, false, false])
        let group = try XCTUnwrap(model.editing.first)
        XCTAssertTrue(group.isPins)
        XCTAssertFalse(group.hasHidden)
        let listed = group.categories.map(\.id)
        XCTAssertEqual(listed.map { LiveSidebarModel.section($0, in: group.id) }, model.rows.filter(\.isPinned).map(\.section))
        XCTAssertTrue(model.place(listed[3], in: group.id, at: 0, of: listed))
        XCTAssertEqual(pins(), ["a1", "a2", "b2", "a3"])
        XCTAssertFalse(model.place(listed[0], in: group.id, at: 3, of: listed), "Chosen in the order from before")
        model.move(.group(playlistID: id, groupID: "3"), by: -1)
        XCTAssertEqual(pins(), ["a1", "a2", "a3", "b2"])
        XCTAssertFalse(model.canMove(.group(playlistID: other, groupID: "2"), by: 1))
        // One the service drops keeps its place for when it's back.
        let usual = service.groups
        service.groups = #"[{"category_id":"1","category_name":"News"},{"category_id":"3","category_name":"Docks"}]"#
        await store.refresh(id)
        XCTAssertEqual(pins(), ["a1", "a3", "b2"])
        store.placePin("2", in: other, at: 0)
        XCTAssertEqual(pins(), ["b2", "a1", "a3"])
        service.groups = usual
        await store.refresh(id)
        XCTAssertEqual(pins(), ["b2", "a1", "a2", "a3"])
        // The pin in Edit Sidebar takes one out.
        XCTAssertTrue(model.setHidden(true, listed[1], in: group.id))
        XCTAssertEqual(pins(), ["a1", "a2", "a3"])
    }

    /// The ones left in a playlist's list move among themselves, and one
    /// that's unpinned comes back where it was.
    func testAnOrderLeavesRoomForThePinnedOnes() async throws {
        let store = makeStore(), id = try await add(store)
        store.pinCategory("2", in: id)
        store.placeCategory("4", in: id, at: 0)
        XCTAssertEqual(store.categories(in: id).map(\.id), ["4", "1", "3"])
        store.placeCategory("4", in: id, at: 1)
        XCTAssertEqual(store.categories(in: id).map(\.id), ["1", "4", "3"])
        store.placeCategory("1", in: id, at: 2)
        XCTAssertEqual(store.categories(in: id).map(\.id), ["4", "3", "1"])
        store.unpinCategory("2", in: id)
        XCTAssertEqual(store.categories(in: id).map(\.id), ["2", "4", "3", "1"])
    }

    /// Two devices pin different ones and keep both. The same one unpinned
    /// later goes from both.
    func testPinsFromTwoDevicesMeet() throws {
        var left = Choices(), right = Choices()
        left.pin("1", "One", place: 1, at: 10)
        right.pin("2", "Two", place: 1, at: 20)
        right.pin("1", "One", place: 2, at: 5)
        var met = Choices.merged(left, right)
        XCTAssertEqual(met, Choices.merged(right, left))
        XCTAssertEqual(met.pinPlaces.mapValues(\.value), ["1": 1, "2": 1])
        right.unpin("1", at: 30)
        met = Choices.merged(met, right)
        XCTAssertFalse(met.isPinned("1"))
        XCTAssertTrue(met.isPinned("2"))
        let read = try JSONDecoder().decode(Choices.self, from: JSONEncoder().encode(met))
        XCTAssertEqual(read, met)
        // Another account under the same IDs.
        var other = met
        other.check([.init(id: "2", name: "Something Else", count: 1)], at: 40)
        XCTAssertFalse(other.isPinned("2"))
        // Removed with its playlist, and forgotten in time.
        met.drop(upTo: 25)
        XCTAssertEqual(met.pins.mapValues(\.value), ["1": nil])
        met.forget(upTo: 100)
        XCTAssertTrue(met.isEmpty)
        // There's a limit, and one too many isn't made.
        var many = Choices()
        for place in 0..<Choices.pinLimit { many.pin("c\(place)", "a", place: place, at: Int64(1 + place)) }
        XCTAssertFalse(Choices.isTooMuch(["a": many]))
        many.pin("more", "a", place: 200, at: 900)
        XCTAssertTrue(Choices.isTooMuch(["a": many]))
    }

    /// What one device does without having heard from another never brings a
    /// pin back, or hides what was just taken out.
    func testDevicesApartNeverBringAPinBack() {
        func pinned(_ choices: Choices) -> [String] { choices.pins.filter { $0.value.value != nil }.keys.sorted() }
        func met(_ left: Choices, _ right: Choices, line: UInt = #line) -> Choices {
            let met = Choices.merged(left, right)
            XCTAssertEqual(met, Choices.merged(right, left), line: line)
            XCTAssertEqual(met, Choices.merged(met, left), line: line)
            return met
        }
        var both = Choices()
        for (place, id) in ["a", "b", "c"].enumerated() { both.pin(id, id, place: place + 1, at: Int64(10 + place)) }
        // Taken out here, and moved about there afterwards.
        var here = both, there = both
        here.unpin("b", at: 20)
        for (place, id) in ["c", "a", "b"].enumerated() { there.pinPlaces[id] = .init(value: place + 1, at: 30) }
        var result = met(here, there)
        XCTAssertEqual(pinned(result), ["a", "c"])
        XCTAssertEqual(result.pinPlaces.mapValues(\.value), ["a": 2, "c": 1])
        // Reset here, without one that was pinned there before it.
        here = both
        there = both
        there.pin("d", "d", place: 4, at: 20)
        here.reset(at: 30)
        XCTAssertEqual(pinned(met(here, there)), [])
        there.pin("e", "e", place: 5, at: 40)
        XCTAssertEqual(pinned(met(here, there)), ["e"], "Pinned since")
        // Hide All there, and then one taken out here.
        here = both
        there = both
        there.setAll(isHidden: true, at: 20)
        here.unpin("a", at: 30)
        result = met(here, there)
        XCTAssertFalse(result.isHidden(category: "a"))
        XCTAssertTrue(result.isHidden(category: "other"))
        // It's remembered for as long as it's what shows it.
        result.forget(upTo: 1_000)
        XCTAssertFalse(result.isHidden(category: "a"))
        // Until something is chosen for it, or for all of them, again.
        var again = result
        again.set(category: "a", "a", isHidden: true, at: 2_000)
        XCTAssertTrue(again.isHidden(category: "a"))
        again = result
        again.setAll(isHidden: true, at: 2_000)
        XCTAssertTrue(again.isHidden(category: "a"))
        // A hundred more taken out don't push the first out of memory.
        here = both
        here.unpin("a", at: 20)
        for place in 0..<(Choices.pinLimit + 5) {
            here.pin("x\(place)", "x", place: 9, at: Int64(30 + 2 * place))
            here.unpin("x\(place)", at: Int64(31 + 2 * place))
        }
        var trimmed = ["p": here]
        Choices.trim(&trimmed)
        XCTAssertEqual(pinned(met(trimmed["p"] ?? .init(), both)), ["b", "c"])
    }

    /// Unpinning needs no room, though 1,000 categories were chosen one by one.
    func testUnpinningAlwaysWorks() async throws {
        let store = makeStore(), first = try await add(store), second = try await add(store, "sunset")
        store.pinCategory("3", in: second)
        store.setAllCategories(in: second, areHidden: true)
        var choices = LiveSidebarChoices()
        for place in 0..<LiveSidebarChoices.categoryLimit { choices.set(category: "x\(place)", "Old", isHidden: true, at: Int64(5 + place)) }
        var document = try JSONDecoder().decode(LivePlaylistDocument.self, from: try XCTUnwrap(saved.data[saved.scope]))
        document.entries[try XCTUnwrap(document.entries.firstIndex { $0.playlist.id == first })].sidebar = choices
        saved.data[saved.scope] = try JSONEncoder().encode(document)
        let again = makeStore()
        await again.refresh(second)
        XCTAssertTrue(again.unpinCategory("3", in: second))
        XCTAssertEqual(again.groups(in: second).map(\.id), ["3"])
    }

    /// Another account's channels can come before its categories do. What was
    /// pinned waits to be checked, past a relaunch too.
    func testPinsAreCheckedOnceAnotherAccountsCategoriesCome() async throws {
        let store = makeStore(), id = try await add(store)
        store.pinCategory("3", in: id)
        store.pinCategory("4", in: id)
        service.groups = "[]"
        try await store.signIn(id, .init(address: "http://third.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.pins, [])
        service.groups = #"[{"category_id":"1","category_name":"News"},{"category_id":"3","category_name":"Something Else"},{"category_id":"4","category_name":"UK| Sport"}]"#
        let again = makeStore()
        await again.refresh(id)
        XCTAssertEqual(again.pins.map(\.group.id), ["4"])
        XCTAssertEqual(again.groups(in: id).map(\.id), ["1", "3", LivePlaylistGroup.otherID])
    }

    /// Two categories now, and 2,000 remembered that the service has dropped:
    /// an order that wouldn't come back isn't taken.
    func testAnOrderIsCheckedHoweverFewThereAreNow() async throws {
        let count = LiveSidebarChoices.orderLimit
        func serve(_ ids: ClosedRange<Int>) { service.groups = "[" + ids.map { #"{"category_id":"\#($0)","category_name":"C\#($0)"}"# }.joined(separator: ",") + "]" }
        serve(1...count)
        let store = makeStore(), id = try await add(store)
        XCTAssertTrue(store.placeCategory("2", in: id, at: 0))
        serve(5_001...5_002)
        await store.refresh(id)
        XCTAssertEqual(store.categories(in: id).map(\.id), ["5001", "5002", LivePlaylistGroup.otherID])
        XCTAssertFalse(store.placeCategory("5002", in: id, at: 0))
        XCTAssertEqual(store.categories(in: id).map(\.id), ["5001", "5002", LivePlaylistGroup.otherID])
    }

    /// An order has a limit. A move that comes back as it was made is kept,
    /// and one that wouldn't is refused.
    func testAnOrderTooLongToKeepIsRefused() async throws {
        let count = LiveSidebarChoices.orderLimit + 2
        service.groups = "[" + (1...count).map { #"{"category_id":"\#($0)","category_name":"C\#($0)"}"# }.joined(separator: ",") + "]"
        let store = makeStore(), id = try await add(store)
        XCTAssertEqual(store.categories(in: id).count, count)
        XCTAssertFalse(store.placeCategory("1", in: id, at: count - 1))
        XCTAssertEqual(store.categories(in: id).first?.id, "1")
        XCTAssertEqual(store.sort(of: id), .playlist)
        XCTAssertTrue(store.placeCategory("9", in: id, at: 0))
        XCTAssertEqual(store.categories(in: id).prefix(3).map(\.id), ["9", "1", "2"])
        XCTAssertEqual(store.categories(in: id).last?.id, String(count))
    }

    /// The same service at a new address keeps everything. Another one's IDs
    /// mean other things.
    func testAnotherAccountKeepsOnlyWhatHasTheSameName() async throws {
        let store = makeStore(), id = try await add(store)
        store.setAllCategories(in: id, areHidden: true)
        store.setCategory("3", in: id, isHidden: false)
        store.setCategory("4", in: id, isHidden: false)
        store.placeCategory("4", in: id, at: 0)
        store.hideChannel("broadcast.\(id).4")
        try await store.signIn(id, .init(address: "http://new.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.groups(in: id).map(\.id), ["4", "3"])
        XCTAssertEqual(store.hiddenChannelCount(in: id), 1)

        service.groups = #"[{"category_id":"3","category_name":"Docks"},{"category_id":"4","category_name":"Films"}]"#
        service.channels[3]["name"] = "Beacon"
        try await store.signIn(id, .init(address: "http://third.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.groups(in: id).map(\.id), ["3"])
        XCTAssertEqual(store.categories(in: id).map(\.id), ["3", "4", LivePlaylistGroup.otherID])
        XCTAssertEqual(store.hiddenChannelCount(in: id), 0)

        // With none left of the few that were shown, hiding the rest would
        // leave nothing.
        service.groups = #"[{"category_id":"3","category_name":"Series"},{"category_id":"4","category_name":"Kids"}]"#
        try await store.signIn(id, .init(address: "http://fourth.example", username: "harbour", password: "tide-4417"))
        XCTAssertEqual(store.groups(in: id).count, 3)
        XCTAssertFalse(store.hidesNewCategories(in: id))
    }

    /// Vivid's own category has its name in the viewer's language, and the
    /// choices made about it outlast a change of that.
    func testChoicesAboutOtherOutlastItsName() {
        func other(_ name: String) -> LivePlaylistGroup { LivePlaylistGroup(id: LivePlaylistGroup.otherID, name: name, count: 1) }
        var choices = LiveSidebarChoices()
        choices.set(category: other("Other").id, other("Other").lastingName, isHidden: true, at: 1)
        choices.check([other("Sonstige")], at: 2)
        XCTAssertTrue(choices.isHidden(category: LivePlaylistGroup.otherID))
        XCTAssertEqual(LivePlaylistGroup(id: "3", name: "Sport", count: 1).lastingName, "Sport")
    }
}
