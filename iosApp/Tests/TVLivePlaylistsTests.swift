#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// The playlists' side of the Apple TV page over a stand-in playlist and a
/// sample library: the sidebar, a playlist's guide, the menus and Edit Order,
/// and that the page's own guide is as it was whenever they don't have the
/// remote.
@MainActor
final class TVLivePlaylistsTests: XCTestCase {
    private var standIn: LivePageStandIn!
    private var service: StandInXtream!
    private var saved: Data?
    private var passwords: [String: String] = [:]
    private var folder: URL!
    private var playlists: LivePlaylistStore!
    private var playlist: LivePlaylist!
    private var pressed: [String] = []
    private var topBar = 0

    private typealias Direction = LivePlaylistGuideNavigation.Direction

    override func setUp() async throws {
        standIn = LivePageStandIn()
        service = StandInXtream()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TVLivePlaylistsTests-" + UUID().uuidString)
        saved = nil
        passwords = [:]
        pressed = []
        topBar = 0
        playlists = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, client: service.client, disk: LivePlaylistDiskCache(folder: folder),
            load: { [weak self] _ in self?.saved }, save: { [weak self] data, _ in self?.saved = data },
            password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return self != nil
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil },
            library: { [weak self] in self?.standIn.store.channels ?? [] }
        ))
    }

    override func tearDown() async throws {
        standIn.cleanUp()
        try? FileManager.default.removeItem(at: folder)
    }

    /// The category every channel is in, which is what the playlist shows.
    private var whole: LiveSection { .group(playlistID: playlist.id, groupID: "2") }

    private func addPlaylist(inOneCategory: Bool = true) async throws {
        for place in service.channels.indices where inOneCategory { service.channels[place]["category_id"] = "2" }
        playlist = try await playlists.add(LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"))
    }

    /// The page as it is once it has appeared, with the guide in focus.
    private func page(rightToLeft: Bool = false) -> TVLiveModel {
        let model = TVLiveModel(isRightToLeft: rightToLeft, store: standIn.store, catalogue: standIn.catalogue)
        model.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        model.onTopBar = { [unowned self] in self.topBar += 1 }
        model.secondBackWait = nil
        addTeardownBlock { @MainActor in model.disappeared() }
        model.appeared()
        model.canvas.layoutIfNeeded()
        model.guideFocusChanged(true)
        return model
    }

    private func side(on page: TVLiveModel) -> TVLivePlaylists {
        let side = TVLivePlaylists(page: page, store: playlists, library: standIn.store)
        side.feed.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        side.onTopBar = { [unowned self] in self.topBar += 1 }
        side.pressBroadcast = { [unowned self] in self.pressed.append($0.name) }
        addTeardownBlock { @MainActor in side.disappeared() }
        side.appeared()
        return side
    }

    private func row(_ section: LiveSection, in side: TVLivePlaylists) throws -> LiveSidebarModel.Row {
        try XCTUnwrap(side.sidebar.rows.first { $0.section == section })
    }

    /// Opens the sidebar and chooses a section in it.
    private func choose(_ section: LiveSection, in side: TVLivePlaylists) throws {
        side.openSidebar()
        XCTAssertEqual(side.zone, .sidebar)
        side.choose(try row(section, in: side))
        side.feed.canvas.layoutIfNeeded()
    }

    private func name(_ focus: TVLivePlaylists.Focus?, in side: TVLivePlaylists) -> String? {
        focus.flatMap { side.feed.list.item(at: $0.row) }.map(\.name)
    }

    private var favouriteNames: [String] { playlists.favourites.map(\.name) }

    private func favourite(_ names: [String]) {
        let channels = playlists.broadcasts(in: .playlist(id: playlist.id))
        for name in names {
            if let channel = channels.first(where: { $0.name == name }) { playlists.setFavourite(channel.id, true) }
        }
    }

    // MARK: Without a playlist

    func testWithoutAPlaylistThePageHasNoSidebarAndLeftDoesNothing() async throws {
        try await standIn.add(["c1", "c2"])
        let page = page()
        XCTAssertFalse(LiveSidebarModel(store: playlists).isAvailable)
        XCTAssertNil(page.playlistSide)
        let box = page.focus
        XCTAssertNotNil(box)
        page.move(TVLiveGuideNavigation.Direction.left)
        XCTAssertEqual(page.focus, box)
        XCTAssertEqual(page.canvas.focus, box)
        XCTAssertFalse(page.isStoodDown)
        XCTAssertEqual(page.zone, .guide)
        // Standing up a page that never stood down changes nothing.
        page.standUp(landing: true)
        XCTAssertEqual(page.focus, box)
        // Back with nothing playing still goes to the top bar.
        page.back()
        XCTAssertEqual(topBar, 1)
    }

    // MARK: The sidebar

    func testLeftFromAChannelOpensTheSidebarAndClosingLeavesTheGuideAsItWas() async throws {
        try await standIn.add(["c1", "c2"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        XCTAssertEqual(side.zone, .own)
        XCTAssertFalse(page.isStoodDown)
        page.move(TVLiveGuideNavigation.Direction.down)
        let box = page.focus
        let offset = page.canvas.offset
        page.move(TVLiveGuideNavigation.Direction.left)
        XCTAssertEqual(side.zone, .sidebar)
        XCTAssertTrue(side.isSidebarOpen && side.isSidebarMounted)
        XCTAssertTrue(page.isStoodDown)
        XCTAssertNil(page.canvas.focus, "The box is gone under the panel")
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(.library)), "It opens on the current section")
        XCTAssertEqual(page.focus, box, "The page remembers where its box was")

        side.closeSidebar()
        XCTAssertEqual(side.zone, .own)
        XCTAssertFalse(side.isSidebarOpen)
        XCTAssertFalse(page.isStoodDown)
        XCTAssertEqual(page.focus, box)
        XCTAssertEqual(page.canvas.focus, box)
        XCTAssertEqual(page.canvas.offset, offset)
        XCTAssertNil(side.defaultTarget(voiceOver: false))
    }

    func testLeftFromALaterTitleStepsBackAndOpensNothing() async throws {
        try await standIn.add(["c1"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        page.move(TVLiveGuideNavigation.Direction.right)
        guard case .programme? = page.focus else { return XCTFail("Right should land on a later title") }
        page.move(TVLiveGuideNavigation.Direction.left)
        XCTAssertEqual(side.zone, .own)
        guard case .channel? = page.focus else { return XCTFail("Left should come back to the channel") }
        page.move(TVLiveGuideNavigation.Direction.left)
        XCTAssertEqual(side.zone, .sidebar)
    }

    func testChoosingMyChannelsAgainChangesNothing() async throws {
        try await standIn.add(["c1", "c2"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        page.move(TVLiveGuideNavigation.Direction.down)
        let box = page.focus
        try choose(.library, in: side)
        XCTAssertEqual(side.zone, .own)
        XCTAssertEqual(page.focus, box)
        XCTAssertFalse(page.isStoodDown)
    }

    /// A press on a playlist's name puts its categories away and keeps the
    /// remote, and nothing under the panel changes.
    func testAPressOnAPlaylistClosesItAndKeepsTheFocus() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down)
        let box = side.focus
        side.openSidebar()
        let name = try row(.playlist(id: playlist.id), in: side)
        side.focusChanged(to: .playlists(.row(.section(whole))))
        side.focusChanged(to: .playlists(.row(name.id)))
        side.choose(name)
        XCTAssertTrue(playlists.isClosed(playlist.id))
        XCTAssertTrue(side.isSidebarOpen)
        XCTAssertEqual(side.zone, .sidebar)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(name.id))
        XCTAssertEqual(side.section, whole)
        // It opens again on the name, in its category's place.
        side.closeSidebar()
        XCTAssertEqual(side.focus, box)
        side.openSidebar()
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(name.id))
        side.choose(name)
        XCTAssertFalse(playlists.isClosed(playlist.id))
        XCTAssertEqual(side.sidebar.rows.filter(\.isCategory).count, 4)
    }

    /// Held, Down stops at the last channel. Another press goes round.
    func testDownFromTheEndGoesRoundToTheTop() async throws {
        service.channels = (1...30).map { ["stream_id": $0, "name": "Channel \($0)", "category_id": "2"] }
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down, repeats: 0, at: 100)
        for repeats in 1...60 { side.move(Direction.down, repeats: repeats, at: 100.4 + Double(repeats) * 0.1) }
        XCTAssertEqual(name(side.focus, in: side), "Channel 30")
        XCTAssertTrue(side.isAtEnd)
        side.move(Direction.down, at: 106.5)
        XCTAssertEqual(name(side.focus, in: side), "Channel 30", "Too soon after")
        side.move(Direction.down, isSwipe: true, at: 106.9)
        XCTAssertEqual(name(side.focus, in: side), "Channel 30", "A swipe stops there, however long after")
        side.move(Direction.down, at: 107.5)
        XCTAssertEqual(name(side.focus, in: side), "Channel 1")
        XCTAssertFalse(side.isAtEnd)
        XCTAssertEqual(side.feed.canvas.offset, .zero)
    }

    func testAPlaylistAddedFromTheSidebarIsShown() async throws {
        try await standIn.add(["c1"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        var asked = 0
        side.onAddPlaylist = { asked += 1 }
        side.openSidebar()
        side.choose(try XCTUnwrap(side.sidebar.rows.last))
        XCTAssertEqual(asked, 1, "Add Playlist is the last row, and opens the form")
        XCTAssertEqual(side.zone, .sidebar, "The panel stays open under the form")
        // The form added one.
        side.added(playlist)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.section, whole)
        XCTAssertFalse(side.isSidebarOpen)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
    }

    func testTheSidebarsRefreshReadsEveryPlaylistAgainAndMovesNothing() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down)
        let box = side.focus
        side.openSidebar()
        service.clear()
        side.refreshEverything()
        XCTAssertTrue(side.isRefreshing)
        // A second press while it runs does nothing.
        side.refreshEverything()
        for _ in 0..<500 where side.isRefreshing { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(side.isRefreshing)
        let asked = service.requests.compactMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "action" }?.value }
        XCTAssertEqual(asked.filter { $0 == "get_live_streams" }.count, 1, "The channels are read once")
        XCTAssertFalse(asked.contains { $0.contains("vod") || $0.contains("series") }, "Never the films or series")
        XCTAssertEqual(side.zone, .sidebar, "The panel stays open")
        XCTAssertEqual(side.focus, box, "Nothing on screen moves")
        XCTAssertEqual(side.section, whole)
    }

    /// The page that pressed Refresh can go before it's done, as Apple TV's
    /// does when another tab is chosen: the note it put up is still ended.
    func testTheRefreshNoteIsEndedAfterItsPageHasGone() async throws {
        try await addPlaylist()
        var said: [String?] = []
        var refresh: LiveQuickRefresh? = LiveQuickRefresh(store: playlists, say: { words, _ in said.append(words) })
        refresh?.start()
        XCTAssertEqual(said.count, 1, "It says it has begun")
        refresh = nil
        for _ in 0..<500 where playlists.refreshingEverything == .running { try await Task.sleep(for: .milliseconds(10)) }
        for _ in 0..<100 where said.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(said.count, 2, "How it ended is said, though nothing holds the one that began it")
        XCTAssertNotEqual(said.last ?? nil, LiveQuickRefresh.workingWords)
    }

    // MARK: Add Playlist's form over the page

    /// If the form's cover takes the page away while the sidebar is open over
    /// My Channels, the page's own guide has the remote when it's back.
    func testACoverOverTheOpenSidebarLeavesMyChannelsWithTheRemote() async throws {
        try await standIn.add(["c1"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        side.openSidebar()
        XCTAssertTrue(page.isStoodDown)
        // The order a cover that removes the page gives: gone, closed, back.
        side.disappeared()
        XCTAssertEqual(side.zone, .own)
        XCTAssertFalse(page.isStoodDown, "My Channels' guide isn't left disabled")
        side.formClosed()
        side.appeared()
        XCTAssertEqual(side.zone, .own)
        XCTAssertFalse(side.isSidebarOpen)
        XCTAssertFalse(page.isStoodDown)
        XCTAssertEqual(side.section, .library)
        // And the sidebar opens again.
        side.openSidebar()
        XCTAssertEqual(side.zone, .sidebar)
        XCTAssertTrue(page.isStoodDown)
    }

    /// The same cover, closed by adding a playlist: it's shown all the same.
    func testAPlaylistAddedUnderACoverIsShown() async throws {
        try await standIn.add(["c1"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        side.openSidebar()
        side.disappeared()
        side.added(playlist)
        side.formClosed()
        side.appeared()
        XCTAssertEqual(side.section, whole)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.feed.section, whole)
        XCTAssertTrue(page.isStoodDown, "The playlist's guide has the remote, not the page's own")
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
    }

    /// The last playlist goes while Favourites shows: it isn't still chosen
    /// when another is added.
    /// Leaving Live for another tab takes its page away. The next one shows
    /// the same section, with the box on the channel it was on.
    func testLiveComesBackToTheChannelItWasLeftOn() async throws {
        try await addPlaylist()
        let first = page(), before = side(on: first)
        try choose(whole, in: before)
        before.move(Direction.down)
        let left = try XCTUnwrap(before.focus)
        XCTAssertNotEqual(name(left, in: before), before.feed.list.playable(from: 0).map { before.feed.list[$0].name })
        // The way out is through the top bar, which takes the box first.
        before.leftForTopBar()
        XCTAssertNil(before.focus)
        before.disappeared()
        first.disappeared()

        let after = side(on: page())
        XCTAssertEqual(after.section, whole)
        XCTAssertEqual(after.zone, .guide)
        XCTAssertEqual(after.focus?.channelID, left.channelID)
    }

    /// One chosen in Search has the box, and not the channel it was left on,
    /// whether the page was kept meanwhile or is a new one.
    func testAChannelChosenInSearchHasTheBox() async throws {
        service.channels = (1...30).map { ["stream_id": $0, "name": "Channel \($0)", "category_id": $0 > 25 ? "3" : "2"] }
        try await addPlaylist(inOneCategory: false)
        let first = page(), side = side(on: first)
        try choose(whole, in: side)
        side.move(Direction.down)
        func open(_ stream: Int) throws {
            side.leftForTopBar()
            let channel = try XCTUnwrap(playlists.broadcast("broadcast.\(playlist.id).\(stream)"))
            LiveOpening.shared.open(channel, plays: false, router: AppRouter(), store: playlists)
        }
        // Kept, and in the same category.
        try open(20)
        side.disappeared()
        side.appeared()
        side.guideFocusChanged(true)
        XCTAssertEqual(name(side.focus, in: side), "Channel 20")
        XCTAssertNil(LiveOpening.shared.channel, "It's only shown")
        XCTAssertNil(playlists.wantedChannel, "Once")
        // Kept, and in another.
        try open(28)
        side.disappeared()
        side.appeared()
        side.guideFocusChanged(true)
        XCTAssertEqual(name(side.focus, in: side), "Channel 28")
        // A new page.
        try open(9)
        side.disappeared()
        first.disappeared()
        let after = self.side(on: page())
        after.guideFocusChanged(true)
        XCTAssertEqual(name(after.focus, in: after), "Channel 9")
    }

    func testFavouritesIsntStillChosenAfterTheLastPlaylistGoes() async throws {
        try await addPlaylist()
        favourite(["Tide"])
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        XCTAssertEqual(playlists.section, .favourites)
        // As another device takes it away: the sidebar and all it added go.
        playlists.remove(playlist.id)
        side.disappeared()
        XCTAssertEqual(playlists.section, .library)
        XCTAssertEqual(side.zone, .own)
        XCTAssertFalse(page.isStoodDown)
    }

    func testRightToLeftSwapsTheWayIn() async throws {
        try await standIn.add(["c1"])
        try await addPlaylist()
        let page = page(rightToLeft: true)
        let side = side(on: page)
        page.move(MoveCommandDirection.left)
        XCTAssertEqual(side.zone, .own, "Left goes along the evening on a page that reads right to left")
        page.move(MoveCommandDirection.left)
        page.move(MoveCommandDirection.left)
        page.move(MoveCommandDirection.right)
        page.move(MoveCommandDirection.right)
        page.move(MoveCommandDirection.right)
        page.move(MoveCommandDirection.right)
        XCTAssertEqual(side.zone, .sidebar)
    }

    // MARK: A playlist's guide

    func testChoosingAPlaylistShowsItsChannelsAndMyChannelsComesBack() async throws {
        try await standIn.add(["c1", "c2"])
        service.channels[2]["name"] = "##### SPORT #####"
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        page.move(TVLiveGuideNavigation.Direction.down)
        try choose(whole, in: side)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.section, whole)
        XCTAssertFalse(side.isSidebarOpen)
        XCTAssertTrue(page.isStoodDown, "The page's own guide stays stood down under a playlist")
        XCTAssertEqual(side.feed.list.count, 6)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
        XCTAssertEqual(side.feed.canvas.focus, side.focus)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .guide)
        XCTAssertTrue(side.isOnFirstStop)
        guard case .channel(let item, _) = side.subject else { return XCTFail("The words are about the channel") }
        XCTAssertEqual(item.name, "Harbour One")

        // Down passes over a heading, which is never a stop.
        side.move(Direction.down)
        XCTAssertEqual(name(side.focus, in: side), "Harbour Two")
        side.move(Direction.down)
        XCTAssertEqual(name(side.focus, in: side), "Lantern")

        try choose(.library, in: side)
        XCTAssertEqual(side.zone, .own)
        XCTAssertFalse(page.isStoodDown)
        XCTAssertEqual(side.subject, .none)
        // The box lands on the first channel, as nothing is playing.
        XCTAssertEqual(page.focus, .channel(try XCTUnwrap(standIn.store.channels.first).id))
        XCTAssertEqual(page.canvas.focus, page.focus)
    }

    func testACategoryListsOnlyItsOwnChannels() async throws {
        try await addPlaylist(inOneCategory: false)
        let page = page()
        let side = side(on: page)
        try choose(.group(playlistID: playlist.id, groupID: "4"), in: side)
        XCTAssertEqual(side.feed.list.indices.map { side.feed.list[$0].name }, ["Tide", "Gull"])
        XCTAssertEqual(name(side.focus, in: side), "Tide")
        // The sidebar opens on the section that's showing.
        side.move(Direction.left)
        XCTAssertEqual(side.zone, .sidebar)
        XCTAssertNil(side.feed.canvas.focus)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(.group(playlistID: playlist.id, groupID: "4"))))
        side.closeSidebar()
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(name(side.focus, in: side), "Tide")
        XCTAssertEqual(side.feed.canvas.focus, side.focus)
    }

    func testUpFromTheFirstChannelGoesToTheTopBarAndDownComesBack() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down)
        side.move(Direction.up)
        XCTAssertEqual(topBar, 0)
        side.move(Direction.up)
        XCTAssertEqual(topBar, 1)
        side.leftForTopBar()
        XCTAssertNil(side.feed.canvas.focus)
        XCTAssertFalse(side.isOnFirstStop)
        guard case .channel = side.subject else { return XCTFail("The words stay as they were") }
        side.focusChanged(to: .playlists(.guide))
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
        XCTAssertEqual(side.feed.canvas.focus, side.focus)
    }

    /// Two quick presses of Back get out of a list of any length, and Down
    /// returns to the channel that was left.
    func testTwoQuickBacksGoUpOnceAndDownReturnsToTheChannel() async throws {
        try await addPlaylist()
        let page = page()
        page.secondBackWait = .milliseconds(120)
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down)
        let left = side.focus
        XCTAssertNotNil(left)
        side.back()
        XCTAssertEqual(topBar, 0, "One press waits for another")
        side.back()
        XCTAssertEqual(topBar, 1)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(topBar, 1, "The first press does nothing more")
        side.leftForTopBar()
        XCTAssertNil(side.focus)
        side.focusChanged(to: .playlists(.guide))
        XCTAssertEqual(side.focus, left)
        // One press alone still does what it did: with nothing playing, up.
        side.back()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(topBar, 2)
    }

    /// Left straight after Back opens the sidebar, and Back is forgotten.
    func testBackIsForgottenOnceTheSidebarOpens() async throws {
        try await standIn.add(["c1"])
        try await addPlaylist()
        let page = page()
        page.secondBackWait = .milliseconds(60)
        let side = side(on: page)
        page.back()
        page.move(TVLiveGuideNavigation.Direction.left)
        XCTAssertEqual(side.zone, .sidebar)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(topBar, 0)
        XCTAssertEqual(side.zone, .sidebar)
    }

    /// The same from a playlist's guide, with the sidebar closed again before
    /// the wait was over.
    func testBackIsForgottenThroughAPlaylistsSidebarToo() async throws {
        try await addPlaylist()
        let page = page()
        page.secondBackWait = .milliseconds(60)
        let side = side(on: page)
        try choose(whole, in: side)
        side.back()
        side.openSidebar()
        side.closeSidebar()
        XCTAssertEqual(side.zone, .guide)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(topBar, 0)
    }

    /// Back and then a press, with nothing playing: the channel plays, and the
    /// Back before it does nothing more.
    func testBackIsForgottenOnceAChannelIsPressed() async throws {
        try await addPlaylist()
        let page = page()
        page.secondBackWait = .milliseconds(60)
        let side = side(on: page)
        try choose(whole, in: side)
        side.back()
        side.select()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(pressed, ["Harbour One"])
        XCTAssertEqual(topBar, 0)
    }

    /// Nor does it act on a guide that has taken the place of the one it was
    /// pressed on, as when a refresh drops the category that's open.
    func testBackIsForgottenWhenAnotherGuideComes() async throws {
        try await addPlaylist()
        let page = page()
        page.secondBackWait = .milliseconds(60)
        let side = side(on: page)
        try choose(whole, in: side)
        side.back()
        playlists.choose(.favourites)
        side.sectionChanged()
        XCTAssertEqual(side.zone, .guide)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(topBar, 0)
    }

    func testAPressPlaysAPlaylistsChannel() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down)
        side.select()
        XCTAssertEqual(pressed, ["Harbour Two"])
        // Nothing is pressed under the sidebar or a menu.
        side.hold()
        side.select()
        side.closeMenu()
        side.openSidebar()
        side.select()
        XCTAssertEqual(pressed, ["Harbour Two"])
    }

    func testAnEmptyFavouritesSaysSoAndStillOpensTheSidebar() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertNil(side.focus)
        guard case .message = side.subject else { return XCTFail("It should say there are none") }
        side.hold()
        XCTAssertNil(side.menu)
        side.move(Direction.up)
        XCTAssertEqual(topBar, 1)
        side.move(Direction.left)
        XCTAssertEqual(side.zone, .sidebar)
    }

    func testASectionKeptFromEarlierShowsAgainWhenThePageComesBack() async throws {
        try await addPlaylist()
        let first = page()
        let earlier = side(on: first)
        try choose(whole, in: earlier)
        earlier.disappeared()
        // Another visit to the tab makes the page again.
        let page = page()
        let side = side(on: page)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertTrue(page.isStoodDown)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
    }

    // MARK: Press and hold

    /// Add to Group opens the groups in the menu's place, ticked where the
    /// channel already is.
    func testAddToGroupIsTheMenusSecondStep() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        let one = "broadcast.\(playlist.id).1"
        playlists.addGroup(named: "Footy Night", with: "broadcast.\(playlist.id).4")
        playlists.addGroup(named: "Sunday", with: one)
        let groups = playlists.channelGroups
        side.hold()
        side.perform(.addToGroup, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(side.zone, .menu)
        XCTAssertEqual(side.menu?.isGroups, true)
        XCTAssertEqual(side.menu?.actions, [[.group(groups[0], isIn: false), .group(groups[1], isIn: true)], [.newGroup]])
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .menu(.group(groups[0], isIn: false)))
        side.perform(.group(groups[0], isIn: false), on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
        XCTAssertTrue(playlists.isInGroup(groups[0].id, one))

        // In the group itself a channel can be taken out, and the box goes to
        // the one before it.
        try choose(.channelGroup(id: groups[0].id), in: side)
        XCTAssertEqual(side.feed.list.indices.map { side.feed.list[$0].name }, ["Lantern", "Harbour One"])
        side.move(Direction.down)
        side.hold()
        XCTAssertEqual(side.menu?.actions, [[.addToFavourites, .addToGroup, .removeFromGroup, .rename]])
        side.perform(.removeFromGroup, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(name(side.focus, in: side), "Lantern")
        side.hold()
        side.perform(.removeFromGroup, on: try XCTUnwrap(side.menu).item)
        XCTAssertNil(side.focus)
        XCTAssertEqual(side.subject, .message(title: LiveGroups.emptyTitle, words: LiveGroups.emptyWords))
        // VoiceOver has the groups themselves in place of the step.
        try choose(whole, in: side)
        let item = try XCTUnwrap(side.feed.list.item(at: 0))
        XCTAssertEqual(side.spokenActions(for: item), [.addToFavourites, .group(groups[0], isIn: false), .group(groups[1], isIn: true), .newGroup, .rename, .hideChannel])
    }

    func testHoldingAPlaylistsChannelAddsItToFavourites() async throws {
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        try choose(whole, in: side)
        side.move(Direction.down)
        let box = side.focus
        side.hold()
        XCTAssertEqual(side.zone, .menu)
        let menu = try XCTUnwrap(side.menu)
        XCTAssertEqual(menu.item.name, "Harbour Two")
        XCTAssertEqual(TVLivePlaylistMenu.actions(for: menu.item, in: side.section, store: playlists), [[.addToFavourites, .addToGroup, .rename, .hideChannel]])
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .menu(.addToFavourites))
        // The guide hears nothing under the menu.
        side.move(Direction.down)
        XCTAssertEqual(side.focus, box)

        side.perform(.addToFavourites, on: menu.item)
        XCTAssertEqual(favouriteNames, ["Harbour Two"])
        XCTAssertNil(side.menu)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.focus, box)

        side.hold()
        let again = try XCTUnwrap(side.menu)
        XCTAssertEqual(TVLivePlaylistMenu.actions(for: again.item, in: side.section, store: playlists), [[.removeFromFavourites, .addToGroup, .rename, .hideChannel]])
        side.closeMenu()
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.focus, box)
        XCTAssertEqual(favouriteNames, ["Harbour Two"])
    }

    func testRemovingAFavouritePutsTheBoxOnTheRowThatTookItsPlace() async throws {
        try await addPlaylist()
        favourite(["Harbour One", "Lantern", "Tide"])
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        side.move(Direction.down)
        XCTAssertEqual(name(side.focus, in: side), "Lantern")
        side.hold()
        let menu = try XCTUnwrap(side.menu)
        XCTAssertEqual(TVLivePlaylistMenu.actions(for: menu.item, in: side.section, store: playlists),
                       [[.removeFromFavourites, .addToGroup, .rename], [.editOrder, .sortBy]])
        side.perform(.removeFromFavourites, on: menu.item)
        XCTAssertEqual(favouriteNames, ["Harbour One", "Tide"])
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(name(side.focus, in: side), "Tide")
        XCTAssertEqual(side.focus?.row, 1)

        // The last one: the box goes to the one before it.
        side.hold()
        side.perform(.removeFromFavourites, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
        side.hold()
        side.perform(.removeFromFavourites, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(favouriteNames, [])
        XCTAssertNil(side.focus)
        guard case .message = side.subject else { return XCTFail("Favourites is empty") }
    }

    func testOneOfVividsOwnChannelsIsMarkedFromItsMenuInMyChannels() async throws {
        let own = try await standIn.add(["c1", "c2"])
        try await addPlaylist()
        let page = page()
        let side = side(on: page)
        page.hold()
        XCTAssertEqual(page.zone, .menu)
        let channel = try XCTUnwrap(page.menu?.channel)
        XCTAssertEqual(channel.id, own[0].id)
        page.markFavourite(channel)
        XCTAssertTrue(playlists.isFavourite(own[0].id))
        XCTAssertEqual(page.zone, .guide)
        XCTAssertEqual(page.focus, .channel(own[0].id))
        XCTAssertEqual(side.zone, .own)
        page.hold()
        page.markFavourite(channel)
        XCTAssertFalse(playlists.isFavourite(own[0].id))
        XCTAssertEqual(standIn.store.channels.map(\.id), own.map(\.id), "The channel list itself is never touched")
    }

    func testOneOfVividsOwnChannelsSitsAmongTheFavourites() async throws {
        let own = try await standIn.add(["c1"])
        try await addPlaylist()
        favourite(["Tide"])
        playlists.setFavourite(own[0].id, true)
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        XCTAssertEqual(side.feed.list.indices.map { side.feed.list[$0].kind }, [.broadcast, .own])
        side.move(Direction.down)
        guard case .programme(let item, let programme) = side.subject else { return XCTFail("Its own title is on") }
        XCTAssertEqual(item.kind, .own)
        XCTAssertEqual(programme.channelID, own[0].id)
        // A player of Vivid's own that reads this test's channels, so the
        // press is seen to start one.
        let library = try XCTUnwrap(standIn.store)
        let player = LivePlayback(timetable: .init(channels: { library.channels.map(\.id) }, on: { library.programme($0, at: $1) },
                                                   after: { library.programme(after: $0) }, couldNotPlay: { _ in })) {
            let model = PlayerViewModel()
            model.vividPlaybackController.setMuted(true)
            model.debugFreshLoadInterceptor = { _, _ in true }
            return model
        }
        player.asksWhoIsWatching = { false }
        addTeardownBlock { @MainActor in player.stop() }
        side.own = player
        XCTAssertNil(player.channelID)
        side.select()
        XCTAssertEqual(player.channelID, own[0].id, "The press starts the channel on Vivid's own player")
        XCTAssertEqual(pressed, [], "It plays on Vivid's own player, not the live one")
    }

    func testSortByStepsInPlaceAndKeepsTheViewersOwnOrder() async throws {
        try await addPlaylist()
        favourite(["Tide", "Harbour One", "Lantern"])
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        side.move(Direction.down)
        side.move(Direction.down)
        XCTAssertEqual(name(side.focus, in: side), "Lantern")
        side.hold()
        let item = try XCTUnwrap(side.menu).item
        side.perform(.sortBy, on: item)
        XCTAssertEqual(playlists.favouriteSort, .name)
        XCTAssertEqual(favouriteNames, ["Harbour One", "Lantern", "Tide"])
        XCTAssertEqual(side.zone, .menu, "The menu stays open")
        XCTAssertEqual(name(side.focus, in: side), "Lantern", "The box stays on the menu's channel")
        XCTAssertEqual(side.focus?.row, 1)
        side.perform(.sortBy, on: item)
        XCTAssertEqual(playlists.favouriteSort, .added)
        side.perform(.sortBy, on: item)
        XCTAssertEqual(playlists.favouriteSort, .custom)
        XCTAssertEqual(favouriteNames, ["Tide", "Harbour One", "Lantern"])
        side.closeMenu()
        XCTAssertEqual(name(side.focus, in: side), "Lantern")
        XCTAssertEqual(side.focus?.row, 2)
    }

    // MARK: Edit Order

    private func editing(_ names: [String], startingOn start: Int = 0) async throws -> TVLivePlaylists {
        try await addPlaylist()
        favourite(names)
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        for _ in 0..<start { side.move(Direction.down) }
        side.hold()
        side.perform(.editOrder, on: try XCTUnwrap(side.menu).item)
        XCTAssertTrue(side.isEditingOrder)
        XCTAssertEqual(side.subject, .editOrder)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.feed.canvas.editing, .init(lifted: nil))
        return side
    }

    /// Pick up, move, press again to put down.
    func testAPressPicksAChannelUpAndAnotherPutsItDown() async throws {
        let side = try await editing(["Harbour One", "Lantern", "Tide"])
        let lifted = try XCTUnwrap(side.focus?.channelID)
        side.editOrder(.selectDown)
        XCTAssertEqual(side.feed.canvas.editing?.lifted, lifted)
        // Let go without moving: it stays up.
        side.editOrder(.selectUp)
        XCTAssertEqual(side.feed.canvas.editing?.lifted, lifted)
        side.move(Direction.down)
        XCTAssertEqual(favouriteNames, ["Lantern", "Harbour One", "Tide"])
        XCTAssertEqual(side.focus?.row, 1)
        XCTAssertEqual(side.focus?.channelID, lifted)
        side.move(Direction.down)
        side.move(Direction.down)
        XCTAssertEqual(favouriteNames, ["Lantern", "Tide", "Harbour One"], "It stops at the end")
        side.editOrder(.selectDown)
        side.editOrder(.selectUp)
        XCTAssertEqual(side.feed.canvas.editing, .init(lifted: nil))
        XCTAssertTrue(side.isEditingOrder)
        // With nothing picked up, Up and Down move the box.
        side.move(Direction.up)
        XCTAssertEqual(name(side.focus, in: side), "Tide")
        XCTAssertEqual(favouriteNames, ["Lantern", "Tide", "Harbour One"])
        // A press plays nothing and a hold opens nothing here.
        side.select()
        side.hold()
        XCTAssertEqual(pressed, [])
        XCTAssertNil(side.menu)
    }

    /// The last favourite goes from another device while the order is being
    /// edited: editing ends by itself, and the remote still has its ways out.
    func testEditOrderEndsWhenTheLastFavouriteGoesElsewhere() async throws {
        let side = try await editing(["Harbour One"])
        let only = try XCTUnwrap(side.focus?.channelID)
        // As sync applies it: straight to the store, with no press here.
        playlists.setFavourite(only, false)
        for _ in 0..<300 where side.isEditingOrder {
            try await Task.sleep(for: .milliseconds(10))
            side.timePassed()
        }
        XCTAssertFalse(side.isEditingOrder, "Nothing is left to put in order")
        XCTAssertNil(side.feed.canvas.editing)
        XCTAssertNil(side.focus)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertNotEqual(side.subject, .editOrder)
        // Back goes to the top bar and Left opens the sidebar, as on any
        // section with nothing in it.
        side.back()
        XCTAssertEqual(topBar, 1)
        side.move(Direction.left)
        XCTAssertTrue(side.isSidebarOpen)
    }

    /// Another device chooses another sort: there's no order of the viewer's
    /// own left to edit, and the box stays on a channel.
    func testEditOrderEndsWhenAnotherSortIsChosenElsewhere() async throws {
        let side = try await editing(["Harbour One", "Lantern"])
        playlists.setFavouriteSort(.name)
        for _ in 0..<300 where side.isEditingOrder {
            try await Task.sleep(for: .milliseconds(10))
            side.timePassed()
        }
        XCTAssertFalse(side.isEditingOrder)
        XCTAssertNil(side.feed.canvas.editing)
        XCTAssertNotNil(side.focus)
        XCTAssertEqual(side.zone, .guide)
    }

    /// Another device changes the favourites while one is picked up here:
    /// it's put down where the order now has it, and Back carries nothing to
    /// a row that no longer means what it did.
    func testALiftEndsWhenTheFavouritesChangeElsewhere() async throws {
        let side = try await editing(["Harbour One", "Lantern", "Tide"], startingOn: 1)
        let lifted = try XCTUnwrap(side.focus?.channelID)
        side.editOrder(.selectDown)
        side.editOrder(.selectUp)
        XCTAssertEqual(side.feed.canvas.editing?.lifted, lifted)
        // As sync applies it: the first favourite goes, with no press here.
        let first = try XCTUnwrap(playlists.favourites.first?.id)
        XCTAssertNotEqual(first, lifted)
        playlists.setFavourite(first, false)
        for _ in 0..<300 where side.feed.canvas.editing?.lifted != nil {
            try await Task.sleep(for: .milliseconds(10))
            side.timePassed()
        }
        XCTAssertEqual(side.feed.canvas.editing, .init(lifted: nil), "It's put down")
        XCTAssertTrue(side.isEditingOrder)
        XCTAssertEqual(favouriteNames, ["Lantern", "Tide"])
        XCTAssertEqual(side.focus?.channelID, lifted)
        // Back leaves, and moves nothing.
        side.back()
        XCTAssertFalse(side.isEditingOrder)
        XCTAssertEqual(favouriteNames, ["Lantern", "Tide"], "Nothing went to the row it used to have")
    }

    /// Another device's order comes in, and a channel is picked up before the
    /// guide has caught up with it: Back never puts it on the row it had in
    /// the old order, over the new one.
    func testAPickUpFromAListThatsBehindKeepsTheNewOrder() async throws {
        let side = try await editing(["Harbour One", "Lantern", "Tide"], startingOn: 2)
        let tide = try XCTUnwrap(side.focus?.channelID)
        XCTAssertEqual(side.focus?.row, 2)
        // As sync applies it. The guide hears of it on a later turn, so the
        // press is on the list it had.
        playlists.moveFavourite(tide, to: 0)
        XCTAssertEqual(name(side.focus, in: side), "Tide")
        side.editOrder(.selectDown)
        side.editOrder(.selectUp)
        for _ in 0..<300 where side.focus?.row != 0 {
            try await Task.sleep(for: .milliseconds(10))
            side.timePassed()
        }
        XCTAssertEqual(side.focus?.row, 0, "The box follows its channel")
        XCTAssertEqual(side.feed.canvas.editing, .init(lifted: nil), "It's put down where the new order has it")
        side.back()
        XCTAssertEqual(favouriteNames, ["Tide", "Harbour One", "Lantern"], "The new order is kept")
    }

    /// VoiceOver's list has no Edit Order: turned on while the order is being
    /// edited, editing ends and the list's buttons work.
    func testVoiceOverComingOnEndsEditOrder() async throws {
        let side = try await editing(["Harbour One", "Lantern"])
        let channel = try XCTUnwrap(side.focus?.channelID)
        side.editOrder(.selectDown)
        side.editOrder(.selectUp)
        side.voiceOverChanged(true)
        XCTAssertFalse(side.isEditingOrder)
        XCTAssertNil(side.feed.canvas.editing)
        XCTAssertEqual(side.zone, .guide)
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .list(channel), "The channel the box was on has the remote")
        side.press(listed: channel)
        XCTAssertEqual(pressed, ["Harbour One"], "A press plays again")
        side.openSidebar()
        XCTAssertEqual(side.zone, .sidebar, "And the sidebar opens")
    }

    /// Hold, move and let go.
    func testAChannelMovedWhileTheButtonIsDownIsPutDownAsItComesUp() async throws {
        let side = try await editing(["Harbour One", "Lantern", "Tide"])
        side.editOrder(.selectDown)
        side.move(Direction.down)
        side.move(Direction.down)
        XCTAssertNotNil(side.feed.canvas.editing?.lifted)
        side.editOrder(.selectUp)
        XCTAssertEqual(side.feed.canvas.editing, .init(lifted: nil))
        XCTAssertEqual(favouriteNames, ["Lantern", "Tide", "Harbour One"])
        XCTAssertEqual(side.focus?.row, 2)
    }

    func testBackTakesAPickedUpChannelHomeAndThenLeaves() async throws {
        let side = try await editing(["Harbour One", "Lantern", "Tide"], startingOn: 2)
        side.editOrder(.selectDown)
        side.editOrder(.selectUp)
        side.move(Direction.up)
        side.move(Direction.up)
        XCTAssertEqual(favouriteNames, ["Tide", "Harbour One", "Lantern"])
        side.back()
        XCTAssertEqual(favouriteNames, ["Harbour One", "Lantern", "Tide"])
        XCTAssertEqual(side.feed.canvas.editing, .init(lifted: nil))
        XCTAssertTrue(side.isEditingOrder)
        XCTAssertEqual(side.focus?.row, 2)
        side.back()
        XCTAssertFalse(side.isEditingOrder)
        XCTAssertNil(side.feed.canvas.editing)
        XCTAssertNotEqual(side.subject, .editOrder)
        XCTAssertEqual(topBar, 0, "Back left Edit Order, not the guide")
    }

    func testEditOrderReturnsToTheViewersOwnOrderFirst() async throws {
        try await addPlaylist()
        favourite(["Tide", "Harbour One"])
        playlists.setFavouriteSort(.name)
        let page = page()
        let side = side(on: page)
        try choose(.favourites, in: side)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One")
        side.hold()
        side.perform(.editOrder, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(playlists.favouriteSort, .custom)
        XCTAssertEqual(name(side.focus, in: side), "Harbour One", "The box stays on the channel it was opened from")
        XCTAssertEqual(side.focus?.row, 1)
        // Neither the sidebar nor the top bar opens out of Edit Order.
        side.move(Direction.left)
        XCTAssertEqual(side.zone, .guide)
        side.move(Direction.up)
        side.move(Direction.up)
        XCTAssertEqual(topBar, 0)
    }
}
#endif
