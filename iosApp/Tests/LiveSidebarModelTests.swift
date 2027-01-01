import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live's sidebar over a stand-in service, and the guide it chooses.
@MainActor
final class LiveSidebarModelTests: XCTestCase {
    private var service: StandInXtream!
    private var store: LivePlaylistStore!
    private var model: LiveSidebarModel!
    private var library: [LiveChannel] = []
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        service = StandInXtream()
        let saved = Saved()
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, now: { [weak self] in self?.now ?? Date() }, client: service.client,
            disk: LivePlaylistDiskCache(folder: nil), load: { _ in saved.data }, save: { data, _ in saved.data = data },
            password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            },
            removePassword: { saved.passwords[$0] = nil }, library: { [weak self] in self?.library ?? [] }
        ))
        model = LiveSidebarModel(store: store)
    }

    @MainActor
    private final class Saved {
        var data: Data?
        var passwords: [String: String] = [:]
    }

    private func add(_ user: String = "harbour", name: String = "Sunrise") async throws -> LivePlaylist {
        try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: user, password: "tide-4417"), name: name)
    }

    private func wait(_ what: String, for condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)")
    }

    func testNoPlaylistNoSidebar() {
        XCTAssertFalse(model.isAvailable)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertEqual(model.section, .library)
        model.choose(.favourites)
        XCTAssertEqual(model.section, .library)
        XCTAssertEqual(store.section, .library)
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testRowsAreThePlaylistsOwnInItsOrder() async throws {
        let playlist = try await add()
        XCTAssertTrue(model.isAvailable)
        // As the service has them: a heading, an odd prefix, two alike.
        XCTAssertEqual(model.rows.map(\.title),
                       [String(localized: "My Channels"), String(localized: "Favourites"), "Sunrise", "### NEWS ###", "UK| Sport", "Docks", "UK| Sport", String(localized: "Add Playlist")])
        XCTAssertEqual(model.rows.map(\.isCategory), [false, false, false, true, true, true, true, false])
        XCTAssertEqual(model.rows.map(\.hasGapAbove), [false, false, true, false, false, false, false, true])
        XCTAssertEqual(model.rows.filter(\.isEmpty).map(\.title), ["### NEWS ###"])
        XCTAssertEqual(Set(model.rows.map(\.id)).count, 8)
        XCTAssertNil(model.rows.last?.section)

        model.stepSort()
        XCTAssertEqual(model.sort, .name)
        XCTAssertEqual(model.rows.map(\.title),
                       [String(localized: "My Channels"), String(localized: "Favourites"), "Sunrise", "### NEWS ###", "Docks", "UK| Sport", "UK| Sport", String(localized: "Add Playlist")])
        model.stepSort()
        XCTAssertEqual(model.rows.map(\.title)[4], "UK| Sport")
        XCTAssertEqual(store.sort(of: playlist.id), .playlist)
    }

    /// One order for every playlist, one added later included.
    func testOneSortForEveryPlaylist() async throws {
        let first = try await add()
        model.setSort(.name)
        let second = try await add("harbour2", name: "Sunset")
        XCTAssertEqual(store.sort(of: second.id), .playlist)
        model.opened()
        XCTAssertEqual(store.sort(of: second.id), .name)
        store.remove(first.id)
        XCTAssertEqual(model.sort, .name)
    }

    func testWhatsChosenGoesWithItsPlaylist() async throws {
        let first = try await add(), second = try await add("harbour2", name: "Sunset")
        XCTAssertEqual(model.section, .library)
        let group = LiveSection.group(playlistID: second.id, groupID: "3")
        model.choose(group)
        XCTAssertEqual(model.section, group)
        XCTAssertEqual(model.title(of: group), "Docks")
        store.remove(second.id)
        XCTAssertEqual(model.section, .library)
        // Favourites goes with the last playlist, and isn't back with the next.
        model.choose(.favourites)
        XCTAssertEqual(model.section, .favourites)
        store.remove(first.id)
        XCTAssertEqual(model.section, .library)
        model.pageAppeared()
        _ = try await add()
        XCTAssertEqual(model.section, .library)
    }

    /// With no channels of their own, the viewer sees the playlist first.
    /// Choosing My Channels is still a choice, even with nothing in it.
    func testLiveOpensOnThePlaylistWhileMyChannelsIsEmpty() async throws {
        store.openOnPlaylist()
        XCTAssertEqual(model.section, .library, "There's no playlist yet")
        let first = try await add()
        _ = try await add("harbour2", name: "Sunset")
        store.openOnPlaylist()
        XCTAssertEqual(model.section, .playlist(id: first.id))
        model.choose(.library)
        store.openOnPlaylist()
        XCTAssertEqual(model.section, .library)
    }

    func testTheGuideShowsTheSectionAndItsGuide() async throws {
        service.channels[2]["name"] = "### X ###"
        let playlist = try await add()
        let feed = LivePlaylistGuideFeed(metrics: .television, mirrored: false, store: store,
                                         logos: LiveChannelLogos(read: { _ in throw URLError(.badURL) }))
        feed.canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 582)
        feed.show(.group(playlistID: playlist.id, groupID: "2"), at: now)
        feed.canvas.layoutIfNeeded()
        XCTAssertEqual(feed.list.count, 3)
        XCTAssertEqual(feed.list[2].kind, .heading)
        // Until it's read the row says nothing, then what's on.
        XCTAssertEqual(feed.canvas.near[0]?.cell.titleLabel.text ?? "", "")
        try await wait("the guide") { feed.canvas.near[0]?.cell.titleLabel.text == "Tides Tonight" }

        // Nothing arrives for one that has none, and then it's said.
        feed.show(.group(playlistID: playlist.id, groupID: "3"), at: now)
        XCTAssertEqual(feed.canvas.near[0]?.cell.titleLabel.text ?? "", "")
        let quiet = feed.list[0].id
        try await wait("it to be read") { self.store.guide.knowledge(quiet) == .read }
        // The row is drawn again a moment after its guide has answered.
        try await wait("it to be said") {
            feed.tick(self.now.addingTimeInterval(2))
            return feed.canvas.near[0]?.cell.titleLabel.text == String(localized: "No Guide")
        }

        // A favourite taken away leaves the list by itself.
        store.setFavourite(feed.list[0].id, true)
        feed.show(.favourites, at: now)
        XCTAssertEqual(feed.list.count, 1)
        var changes = 0
        feed.onChange = { changes += 1 }
        store.setFavourite(feed.list[0].id, false)
        try await wait("the favourite to go") { feed.list.isEmpty }
        XCTAssertGreaterThan(changes, 0)
        feed.stop()
        service.clear()
        feed.tick(now.addingTimeInterval(4))
        XCTAssertTrue(service.requests.isEmpty)
    }

    /// A new reading of the playlist on screen is shown, whichever one was
    /// shown before it.
    func testTheGuideFollowsThePlaylistItShows() async throws {
        let first = try await add(), second = try await add("harbour2", name: "Sunset")
        let feed = LivePlaylistGuideFeed(metrics: .television, mirrored: false, store: store,
                                         logos: LiveChannelLogos(read: { _ in throw URLError(.badURL) }))
        feed.canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 582)
        feed.show(.playlist(id: first.id), at: now)
        feed.show(.playlist(id: second.id), at: now)
        XCTAssertEqual(feed.list.count, 6)
        for count in [5, 4] {
            service.channels.removeLast()
            await store.refresh(second.id)
            try await wait("\(count) channels") { feed.list.count == count }
        }
        feed.stop()
        feed.show(.playlist(id: first.id), at: now)
        XCTAssertEqual(feed.list.count, 6)
        XCTAssertEqual(feed.canvas.near.count, 6)
        feed.stop()
    }

    /// Vivid's own channels stand among the rest with Live's symbol.
    func testVividsOwnChannelsInFavourites() async throws {
        let page = LivePageStandIn()
        let own = LiveChannel(source: .collection(id: "c", kind: .regular, libraryID: 1), sourceName: "Blockbusters", seed: 1, anchor: now)
        library = [own]
        _ = try await add()
        store.setFavourite(own.id, true)
        let feed = LivePlaylistGuideFeed(metrics: .television, mirrored: false, store: store, library: page.store)
        feed.canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 582)
        feed.show(.favourites, at: now)
        feed.canvas.layoutIfNeeded()
        let row = try XCTUnwrap(feed.canvas.near[0])
        XCTAssertEqual(row.item.kind, .own)
        XCTAssertEqual(row.cell.nameLabel.text, "Blockbusters")
        XCTAssertTrue(row.cell.showsSymbol)
        XCTAssertEqual(row.cell.titleLabel.text, LiveGuideText.message(for: .loading))
        feed.stop()
    }
}
