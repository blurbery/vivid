#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// Hiding and ordering from Live's sidebar on Apple TV: where focus goes, what
/// a press, a hold and Back do in Edit Sidebar, and what happens when another
/// device changes the list meanwhile.
@MainActor
final class TVLiveSidebarEditingTests: XCTestCase {
    private typealias RowID = TVLiveSidebarEditing.Row.ID

    private var standIn: LivePageStandIn!
    private var service: StandInXtream!
    private var saved: [String: Data] = [:]
    private var passwords: [String: String] = [:]
    private var folder: URL!
    private var store: LivePlaylistStore!
    private var playlist: LivePlaylist!
    private var profile = "one"
    private var said: [String] = []
    private var topBar = 0

    override func setUp() async throws {
        standIn = LivePageStandIn()
        service = StandInXtream()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TVLiveSidebarEditingTests-" + UUID().uuidString)
        saved = [:]
        passwords = [:]
        profile = "one"
        said = []
        topBar = 0
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { [weak self] in LiveScope(server: "server", profile: self?.profile ?? "one") }, client: service.client,
            disk: LivePlaylistDiskCache(folder: folder),
            load: { [weak self] in self?.saved[$0.profile] }, save: { [weak self] data, scope in self?.saved[scope.profile] = data },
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

    @discardableResult
    private func add(_ user: String = "harbour") async throws -> LivePlaylist {
        let added = try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: user, password: "tide-4417"))
        if playlist == nil || user == "harbour" { playlist = added }
        return added
    }

    /// Categories by number, each with one channel of its own.
    private func fill(_ count: Int) {
        service.groups = "[" + (1...count).map { #"{"category_id":"\#($0)","category_name":"Group \#($0)"}"# }.joined(separator: ",") + "]"
        service.channels = (1...count).map { ["stream_id": $0, "name": "Channel \($0)", "category_id": String($0)] }
    }

    private func side() -> TVLivePlaylists {
        let page = TVLiveModel(isRightToLeft: false, store: standIn.store, catalogue: standIn.catalogue)
        page.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        page.secondBackWait = nil
        page.appeared()
        let side = TVLivePlaylists(page: page, store: store, library: standIn.store)
        side.feed.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        side.onTopBar = { [unowned self] in self.topBar += 1 }
        side.say = { [unowned self] in self.said.append($0) }
        addTeardownBlock { @MainActor in
            side.disappeared()
            page.disappeared()
        }
        side.appeared()
        return side
    }

    private func category(_ id: String) -> LiveSection { .group(playlistID: playlist.id, groupID: id) }
    private func rowID(_ id: String) -> RowID { .category(playlistID: playlist.id, id: id) }

    private func row(_ section: LiveSection, in side: TVLivePlaylists) throws -> LiveSidebarModel.Row {
        try XCTUnwrap(side.sidebar.rows.first { $0.section == section })
    }

    private func perform(_ action: TVLiveSidebarMenu.Action, on section: LiveSection, in side: TVLivePlaylists) throws {
        side.holdSidebar(try row(section, in: side))
        XCTAssertNotNil(side.sidebarMenu)
        side.perform(action, on: try row(section, in: side))
        XCTAssertNil(side.sidebarMenu)
        XCTAssertEqual(side.zone, .sidebar)
    }

    private func edit(_ side: TVLivePlaylists, on id: String? = nil) throws -> TVLiveSidebarEditing {
        if side.zone != .sidebar { side.openSidebar() }
        side.startEditing(on: id.map(category))
        let editing = try XCTUnwrap(side.editing)
        editing.canvas.frame = CGRect(x: 0, y: 0, width: 480, height: 888)
        editing.canvas.layoutIfNeeded()
        return editing
    }

    /// As the watcher and the button report a press held until it picks up.
    private func pickUp(_ editing: TVLiveSidebarEditing, letGo: Bool = true) {
        editing.select(isDown: true)
        editing.hold()
        if letGo { editing.select(isDown: false) }
    }

    /// As they report a short one: the button's own action can come either
    /// side of the watcher's.
    private func press(_ editing: TVLiveSidebarEditing) {
        editing.select(isDown: true)
        editing.select(isDown: false)
        editing.press()
    }

    private var order: [String] { store.categories(in: playlist.id).map(\.id) }
    private var hidden: [String] { store.categories(in: playlist.id).filter(\.isHidden).map(\.id) }

    private func wait(_ what: String, for condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)")
    }

    // MARK: The hold menus

    func testWhatHoldingEachRowOffers() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        func offered(_ section: LiveSection) throws -> [[TVLiveSidebarMenu.Action]] {
            TVLiveSidebarMenu.actions(for: try row(section, in: side), in: side.sidebar)
        }
        XCTAssertEqual(try offered(category("2")), [[.pin, .moveToTop, .rename, .hide], [.edit]])
        XCTAssertEqual(try offered(category("1")), [[.pin, .rename, .hide], [.edit]], "The first one is at the top already")
        XCTAssertEqual(try offered(.playlist(id: playlist.id)), [[.edit]], "There's one playlist, so no order to change")
        for section in [LiveSection.library, .favourites] {
            side.holdSidebar(try row(section, in: side))
            XCTAssertNil(side.sidebarMenu)
        }
        side.holdSidebar(try XCTUnwrap(side.sidebar.rows.last))
        XCTAssertNil(side.sidebarMenu, "Add Playlist has none")

        let second = try await add("harbour2")
        XCTAssertEqual(try offered(.playlist(id: playlist.id)), [[.moveDown], [.edit]])
        XCTAssertEqual(try offered(.playlist(id: second.id)), [[.moveUp], [.edit]])
        // VoiceOver can do all of it, and moves a category by a step too.
        XCTAssertEqual(TVLiveSidebarMenu.spokenActions(for: try row(category("2"), in: side), in: side.sidebar), [.pin, .moveToTop, .rename, .hide, .moveUp, .moveDown, .edit])
    }

    func testAnOpenMenuHasTheRemoteAndBackOnlyClosesIt() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        let held = try row(category("3"), in: side), section = side.section
        side.holdSidebar(held)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .sidebarMenu(.pin))
        // Nothing under it answers.
        side.choose(held)
        side.closeSidebar()
        XCTAssertTrue(side.isSidebarOpen)
        XCTAssertEqual(side.section, section)
        side.closeSidebarMenu()
        XCTAssertNil(side.sidebarMenu)
        XCTAssertTrue(side.isSidebarOpen)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(held.id))
        side.closeSidebar()
        XCTAssertFalse(side.isSidebarOpen)
    }

    func testHidingACategoryPutsFocusOnTheOneThatTookItsPlace() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        try perform(.hide, on: category("2"), in: side)
        XCTAssertEqual(hidden, ["2"])
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
        XCTAssertEqual(said, [TVLiveSidebarMenu.hiddenWords(category: "UK| Sport")])
        // The last in the list gives way to the one before it, not to Add
        // Playlist.
        try perform(.hide, on: category("4"), in: side)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
        try perform(.hide, on: category("3"), in: side)
        try perform(.hide, on: category("1"), in: side)
        // With none left, the playlist's own row.
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(.playlist(id: playlist.id))))
        XCTAssertEqual(said.count, 4)
        side.closeSidebar()
        XCTAssertFalse(side.isSidebarOpen, "And the way out still works")
    }

    func testHidingTheOpenCategoryShowsAnotherUnderThePanel() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        side.choose(try row(category("4"), in: side))
        XCTAssertEqual(side.feed.list.count, 2)
        side.openSidebar()
        try perform(.hide, on: category("4"), in: side)
        XCTAssertEqual(side.section, category("3"), "The one before it, as it was the last")
        XCTAssertEqual(side.feed.section, category("3"))
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))), "Where the focus is too")
        XCTAssertNil(side.feed.canvas.focus, "The box stays away under the panel")
        side.closeSidebar()
        XCTAssertEqual(side.zone, .guide)
        XCTAssertNotNil(side.feed.canvas.focus)
        XCTAssertEqual(side.feed.canvas.focus, side.focus)
    }

    func testMoveToTopKeepsFocusOnTheCategory() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        let reveals = side.reveals
        try perform(.moveToTop, on: category("4"), in: side)
        XCTAssertEqual(order, ["4", "1", "2", "3"])
        XCTAssertEqual(side.sidebar.sort, .custom)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("4"))))
        XCTAssertGreaterThan(side.reveals, reveals, "It can be a long way from where it was")
    }

    /// Another device hides the category whose menu is open here.
    func testAMenuClosesAsItsRowGoes() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        let before = side.sidebar.rows
        side.holdSidebar(try row(category("3"), in: side))
        store.setCategory("3", in: playlist.id, isHidden: true)
        side.sidebarChanged(from: before, to: side.sidebar.rows)
        XCTAssertNil(side.sidebarMenu)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("4"))))
        // The row with focus going by itself is the same.
        let after = side.sidebar.rows
        side.focusChanged(to: .playlists(.row(.section(category("4")))))
        store.setCategory("4", in: playlist.id, isHidden: true)
        side.sidebarChanged(from: after, to: side.sidebar.rows)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("2"))))
        XCTAssertEqual(said, [], "It wasn't hidden here")
    }

    /// It goes under Favourites and takes focus with it, there and back.
    func testPinningACategory() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        try perform(.pin, on: category("3"), in: side)
        XCTAssertEqual(side.sidebar.rows[2].section, category("3"))
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
        try perform(.pin, on: category("2"), in: side)
        XCTAssertEqual(TVLiveSidebarMenu.actions(for: try row(category("2"), in: side), in: side.sidebar), [[.unpin, .rename], [.edit]])
        XCTAssertEqual(TVLiveSidebarMenu.spokenActions(for: try row(category("2"), in: side), in: side.sidebar), [.unpin, .rename, .moveUp, .edit])
        try perform(.unpin, on: category("3"), in: side)
        XCTAssertEqual(side.sidebar.rows.filter(\.isPinned).map(\.section), [category("2")])
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
        XCTAssertEqual(said, [])
    }

    /// The service drops the one with focus: the next pinned one has it.
    func testAPinnedCategoryThatGoesGivesWayToTheNext() async throws {
        try await add()
        for id in ["2", "3"] { store.pinCategory(id, in: playlist.id) }
        let side = side()
        side.openSidebar()
        side.focusChanged(to: .playlists(.row(.section(side.section))))
        side.focusChanged(to: .playlists(.row(.section(category("2")))))
        let before = side.sidebar.rows
        side.sidebarChanged(from: before, to: before.filter { $0.section != category("2") })
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
    }

    /// Edit Sidebar has them first, under a name the box passes by. A press
    /// takes one out and a hold moves it among them.
    func testPinnedCategoriesInEditSidebar() async throws {
        try await add()
        for id in ["2", "3", "4"] { store.pinCategory(id, in: playlist.id) }
        let side = side(), editing = try edit(side, on: "3")
        XCTAssertTrue(editing.rows[0].isHeading)
        XCTAssertEqual(editing.box, 2)
        XCTAssertEqual(editing.hint, .unpin)
        pickUp(editing)
        editing.move(.up)
        editing.move(.up)
        editing.select(isDown: true)
        editing.select(isDown: false)
        XCTAssertEqual(store.pins.map(\.group.id), ["3", "2", "4"])
        editing.move(.up)
        XCTAssertTrue(editing.isOnDone, "Nothing stops on the heading")
        editing.leaveDone()
        press(editing)
        XCTAssertEqual(store.pins.map(\.group.id), ["2", "4"])
        XCTAssertEqual(editing.boxID?.section, category("2"))
        press(editing)
        press(editing)
        XCTAssertTrue(store.pins.isEmpty)
        XCTAssertEqual(order, ["1", "2", "3", "4"])
        XCTAssertEqual(hidden, [])
        editing.back()
        XCTAssertNil(side.editing)
    }

    /// A playlist's place changes under its open menu.
    func testAnOpenMenuOffersWhatItsRowCanDoNow() async throws {
        try await add()
        let other = try await add("sunset"), side = side()
        side.openSidebar()
        side.holdSidebar(try row(.playlist(id: other.id), in: side))
        XCTAssertEqual(side.sidebarMenu?.actions, [[.moveUp], [.edit]])
        side.focusChanged(to: .playlists(.sidebarMenu(.moveUp)))
        let before = side.sidebar.rows
        store.movePlaylist(other.id, by: -1)
        side.sidebarChanged(from: before, to: side.sidebar.rows)
        XCTAssertEqual(side.sidebarMenu?.actions, [[.moveDown], [.edit]])
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .sidebarMenu(.moveDown))
    }

    /// A heading's own category is left, and it's still all hidden.
    func testAPlaylistWithOnlyAHeadingsCategoryLeftSaysItsHidden() async throws {
        fill(2)
        service.channels[1]["name"] = "##### SPORT #####"
        try await add()
        store.setCategory("1", in: playlist.id, isHidden: true)
        store.choose(.playlist(id: playlist.id))
        let side = side()
        XCTAssertEqual(side.section, .playlist(id: playlist.id))
        XCTAssertEqual(side.feed.list.count, 1)
        guard case .message(_, let words) = side.subject else { return XCTFail("It has something to say") }
        XCTAssertEqual(words, String(localized: "Every channel here is hidden."))
    }

    // MARK: Hide Channel

    func testHidingAChannelPutsTheBoxOnTheOneThatTookItsPlace() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        side.choose(try row(category("4"), in: side))
        func name() -> String? { side.focus.flatMap { side.feed.list.item(at: $0.row)?.name } }
        func hide() throws {
            side.hold()
            let item = try XCTUnwrap(side.menu).item
            XCTAssertEqual(TVLivePlaylistMenu.actions(for: item, in: side.section, store: store), [[.addToFavourites, .addToGroup, .rename, .hideChannel]])
            side.perform(.hideChannel, on: item)
            XCTAssertNil(side.menu)
            XCTAssertEqual(side.zone, .guide)
        }
        XCTAssertEqual(name(), "Tide")
        try hide()
        XCTAssertEqual(name(), "Gull")
        XCTAssertEqual(said, [TVLiveSidebarMenu.hiddenWords(channel: "Tide")])
        try hide()
        XCTAssertNil(side.focus)
        XCTAssertEqual(side.subject, .message(title: "UK| Sport", words: String(localized: "Every channel here is hidden.")))
        // The ways out still work.
        side.move(LivePlaylistGuideNavigation.Direction.up)
        XCTAssertEqual(topBar, 1)
        side.move(LivePlaylistGuideNavigation.Direction.left)
        XCTAssertTrue(side.isSidebarOpen)
        side.closeSidebar()
        // Shown again in Settings, it has the box again.
        store.showAllChannels(in: playlist.id)
        try await wait("the channels to be back") { side.focus != nil }
    }

    func testTheLastChannelGivesWayToTheOneBefore() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        side.choose(try row(category("4"), in: side))
        for _ in 0..<8 { side.move(LivePlaylistGuideNavigation.Direction.down) }
        XCTAssertEqual(side.focus.flatMap { side.feed.list.item(at: $0.row)?.name }, "Gull")
        side.hold()
        side.perform(.hideChannel, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(side.focus.flatMap { side.feed.list.item(at: $0.row)?.name }, "Tide")
        XCTAssertEqual(side.feed.canvas.focus, side.focus)
    }

    /// Only headings are left: they're lines, not something that shows.
    func testACategoryWithOnlyAHeadingLeftSaysItsHidden() async throws {
        service.channels[2]["name"] = "##### SPORT #####"
        try await add()
        let side = side()
        side.openSidebar()
        side.choose(try row(category("2"), in: side))
        for channel in store.broadcasts(in: side.section) where !channel.isHeading { store.hideChannel(channel.id) }
        side.feed.reload(animated: false)
        XCTAssertEqual(side.feed.list.count, 1)
        XCTAssertNil(side.focus)
        XCTAssertEqual(side.subject, .message(title: "UK| Sport", words: String(localized: "Every channel here is hidden.")))
    }

    func testAFavouritesMenuHasNoHideChannel() async throws {
        try await add()
        let channel = try XCTUnwrap(store.broadcasts(in: category("4")).first)
        store.setFavourite(channel.id, true)
        XCTAssertEqual(TVLivePlaylistMenu.actions(for: .init(channel), in: .favourites, store: store), [[.removeFromFavourites, .addToGroup, .rename], [.editOrder, .sortBy]])
        XCTAssertEqual(TVLivePlaylistMenu.actions(for: .init(channel), in: .playlist(id: playlist.id), store: store), [[.removeFromFavourites, .addToGroup, .rename, .hideChannel]])
    }

    // MARK: Edit Sidebar

    func testAPressHidesAndShows() async throws {
        try await add()
        let side = side()
        let editing = try edit(side)
        XCTAssertEqual(editing.boxID, rowID("1"), "It opens on the first category")
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .editList)
        XCTAssertEqual(editing.hint, .hide)
        press(editing)
        XCTAssertEqual(hidden, ["1"])
        XCTAssertEqual(editing.boxID, rowID("1"), "The row stays, dimmed, under the box")
        XCTAssertEqual(editing.hint, .show)
        press(editing)
        XCTAssertEqual(hidden, [])
        XCTAssertEqual(editing.hint, .hide)
        XCTAssertEqual(side.sidebar.sort, .playlist, "Hiding alone doesn't change the order")
    }

    func testAPlaylistsRowHidesAndShowsAll() async throws {
        try await add()
        let side = side()
        let editing = try edit(side)
        editing.move(.up)
        XCTAssertEqual(editing.boxID, .playlist(playlist.id))
        XCTAssertEqual(editing.hint, .hideAll)
        press(editing)
        XCTAssertEqual(hidden, ["1", "2", "3", "4"])
        XCTAssertEqual(editing.rows[1].id, .note(playlist.id), "It says what happens to new ones")
        XCTAssertEqual(editing.boxID, .playlist(playlist.id))
        XCTAssertEqual(editing.hint, .showAll)
        // The line is passed over, both ways.
        editing.move(.down)
        XCTAssertEqual(editing.boxID, rowID("1"))
        editing.move(.up)
        XCTAssertEqual(editing.boxID, .playlist(playlist.id))
        // A hold does nothing on a playlist, and hides nothing as it's let go.
        pickUp(editing)
        XCTAssertFalse(editing.isCarrying)
        press(editing)
        XCTAssertEqual(hidden, [])
        XCTAssertFalse(editing.rows.contains(where: \.isNote))
    }

    /// Hold, let go, carry, press.
    func testAHoldPicksUpAndAPressPutsDown() async throws {
        try await add()
        let side = side()
        let editing = try edit(side)
        pickUp(editing)
        editing.press()
        XCTAssertEqual(hidden, [], "Letting go of a hold hides nothing")
        XCTAssertTrue(editing.isCarrying)
        XCTAssertEqual(editing.hint, .carry)
        XCTAssertEqual(editing.canvas.lifted, 1)
        editing.move(.down)
        editing.move(.down)
        XCTAssertEqual(editing.box, 3)
        XCTAssertEqual(editing.boxID, rowID("1"))
        XCTAssertEqual(order, ["1", "2", "3", "4"], "Nothing is saved until it's put down")
        editing.select(isDown: true)
        XCTAssertFalse(editing.isCarrying)
        XCTAssertEqual(order, ["2", "3", "1", "4"])
        // The rest of that press: held on, let go, and the button's own word.
        editing.hold()
        editing.select(isDown: false)
        editing.press()
        XCTAssertFalse(editing.isCarrying, "The press that put it down doesn't pick it up again")
        XCTAssertEqual(hidden, [], "Or hide it")
        XCTAssertEqual(side.sidebar.sort, .custom)
        // And the next press is an ordinary one.
        press(editing)
        XCTAssertEqual(hidden, ["1"])
    }

    /// Hold, move and let go.
    func testACategoryMovedWithTheButtonDownIsPutDownAsItComesUp() async throws {
        try await add()
        let editing = try edit(side(), on: "4")
        pickUp(editing, letGo: false)
        editing.move(.up)
        editing.move(.up)
        editing.select(isDown: false)
        editing.press()
        XCTAssertFalse(editing.isCarrying)
        XCTAssertEqual(order, ["1", "4", "2", "3"])
        XCTAssertEqual(editing.boxID, rowID("4"))
        XCTAssertEqual(hidden, [])
    }

    func testBackTakesACategoryHomeAndThenLeaves() async throws {
        try await add()
        let side = side()
        let editing = try edit(side, on: "3")
        pickUp(editing)
        editing.move(.up)
        editing.move(.up)
        editing.back()
        XCTAssertFalse(editing.isCarrying)
        XCTAssertNotNil(side.editing, "It only did that")
        XCTAssertEqual(editing.boxID, rowID("3"))
        XCTAssertEqual(editing.rows.compactMap(\.id.section), [.playlist(id: playlist.id)] + ["1", "2", "3", "4"].map(category))
        XCTAssertEqual(order, ["1", "2", "3", "4"])
        XCTAssertEqual(side.sidebar.sort, .playlist, "Nothing was moved, so the sort is as it was")
        editing.back()
        XCTAssertNil(side.editing)
        XCTAssertTrue(side.isSidebarOpen, "Back again only leaves Edit Sidebar")
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
        side.closeSidebar()
        XCTAssertFalse(side.isSidebarOpen)
        XCTAssertEqual(topBar, 0)
    }

    func testACategoryStaysInItsPlaylist() async throws {
        try await add()
        let second = try await add("harbour2")
        let side = side()
        side.sidebar.opened()
        let editing = try edit(side, on: "4")
        pickUp(editing)
        editing.move(.down)
        XCTAssertEqual(editing.boxID, rowID("4"), "The next playlist's rows aren't its places")
        for _ in 0..<9 { editing.move(.up) }
        editing.select(isDown: true)
        XCTAssertEqual(order, ["4", "1", "2", "3"])
        XCTAssertEqual(store.categories(in: second.id).map(\.id), ["1", "2", "3", "4"])
        XCTAssertFalse(editing.isOnDone, "Up never leaves a row that's up")
    }

    func testUpFromTheFirstRowReachesDoneAndDownComesBack() async throws {
        try await add()
        let side = side()
        let editing = try edit(side)
        // Held, it stops at the first row.
        for repeats in 1..<5 { editing.move(.up, repeats: repeats) }
        XCTAssertEqual(editing.boxID, .playlist(playlist.id))
        editing.move(.up)
        XCTAssertTrue(editing.isOnDone)
        XCTAssertNil(editing.canvas.box, "The box is only ever in one place")
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .editDone)
        XCTAssertEqual(editing.hint, .done)
        // Select is Done's own now.
        editing.select(isDown: true)
        editing.select(isDown: false)
        editing.press()
        XCTAssertEqual(hidden, [])
        editing.leaveDone()
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .editList)
        XCTAssertEqual(editing.boxID, .playlist(playlist.id))
        editing.move(.up)
        side.endEditing()
        XCTAssertNil(side.editing)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("2"))), "From Done, on the current section")
    }

    /// Leaving from a category that's now hidden, which was the open one.
    func testLeavingFromAHiddenRowLandsOnTheCurrentSection() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        side.choose(try row(category("4"), in: side))
        let editing = try edit(side, on: "4")
        press(editing)
        XCTAssertEqual(side.section, category("3"))
        XCTAssertEqual(side.feed.section, category("3"))
        editing.back()
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .row(.section(category("3"))))
    }

    // MARK: Changes from elsewhere

    /// Another device changes the order while a row is up: it's put down where
    /// the new order has it, and Back carries nothing over that.
    func testALiftEndsWhenTheOrderChangesElsewhere() async throws {
        try await add()
        let side = side()
        let editing = try edit(side, on: "2")
        pickUp(editing)
        editing.move(.down)
        store.moveCategoryToTop("4", in: playlist.id)
        try await wait("the lift to end") { !editing.isCarrying }
        XCTAssertEqual(editing.boxID, rowID("2"))
        XCTAssertNil(editing.canvas.lifted)
        editing.back()
        XCTAssertNil(side.editing, "Back leaves")
        XCTAssertEqual(order, ["4", "1", "2", "3"], "The new order is kept")
    }

    /// The new order is in the store and hasn't reached the list yet.
    func testAPlaceChosenInAnOlderOrderIsntTaken() async throws {
        try await add()
        let editing = try edit(side(), on: "2")
        pickUp(editing)
        editing.move(.down)
        editing.move(.down)
        store.moveCategoryToTop("4", in: playlist.id)
        editing.select(isDown: true)
        XCTAssertEqual(order, ["4", "1", "2", "3"])
        XCTAssertFalse(editing.isCarrying)
        XCTAssertEqual(editing.boxID, rowID("2"))
    }

    /// The category under the box goes between Select going down and up. What
    /// took its place, its playlist here, isn't what was pressed.
    func testAPressIsOnlyForTheRowItBeganOn() async throws {
        fill(2)
        try await add()
        let editing = try edit(side(), on: "2")
        editing.select(isDown: true)
        service.groups = #"[{"category_id":"1","category_name":"Group 1"}]"#
        service.channels[1]["category_id"] = "1"
        await store.refresh(playlist.id)
        try await wait("the category to go") { !editing.rows.contains { $0.id == rowID("2") } }
        XCTAssertEqual(editing.boxID, rowID("1"))
        editing.hold()
        editing.select(isDown: false)
        editing.press()
        XCTAssertEqual(hidden, [])
        XCTAssertFalse(editing.isCarrying)
    }

    /// Another device hides one as Select is down on Hide All, which is Show
    /// All by the time it's up: that isn't what was pressed.
    func testAPressThatWouldDoTheOppositeDoesNothing() async throws {
        try await add()
        let editing = try edit(side())
        editing.move(.up)
        XCTAssertEqual(editing.hint, .hideAll)
        editing.select(isDown: true)
        store.setCategory("4", in: playlist.id, isHidden: true)
        try await wait("Show All") { editing.hint == .showAll }
        editing.select(isDown: false)
        editing.press()
        XCTAssertEqual(hidden, ["4"])
        // The same for one category.
        editing.move(.down)
        XCTAssertEqual(editing.boxID, rowID("1"))
        editing.select(isDown: true)
        store.setCategory("1", in: playlist.id, isHidden: true)
        try await wait("the row to be hidden") { editing.hint == .show }
        editing.select(isDown: false)
        editing.press()
        XCTAssertEqual(hidden, ["1", "4"])
        press(editing)
        XCTAssertEqual(hidden, ["4"])
    }

    /// The same, with Select up again before the rows have been read again:
    /// the row still says Hide All, which is what was pressed.
    func testAPressBeforeTheRowsAreReadAgainDoesNothing() async throws {
        try await add()
        let editing = try edit(side())
        editing.move(.up)
        editing.select(isDown: true)
        store.setCategory("4", in: playlist.id, isHidden: true)
        XCTAssertEqual(editing.hint, .hideAll)
        editing.select(isDown: false)
        editing.press()
        XCTAssertEqual(hidden, ["4"])
        XCTAssertEqual(editing.hint, .showAll)
    }

    /// Another device only hides one: the row that's up stays up.
    func testALiftOutlastsAHideElsewhere() async throws {
        try await add()
        let editing = try edit(side(), on: "2")
        pickUp(editing)
        editing.move(.down)
        store.setCategory("4", in: playlist.id, isHidden: true)
        try await wait("the row to be hidden") { editing.rows.contains { $0.id == self.rowID("4") && $0.isHidden } }
        XCTAssertTrue(editing.isCarrying)
        XCTAssertEqual(editing.box, 3)
        XCTAssertEqual(editing.boxID, rowID("2"))
        editing.select(isDown: true)
        XCTAssertEqual(order, ["1", "3", "2", "4"])
        XCTAssertEqual(hidden, ["4"])
    }

    /// The playlist is read again without the category that's up.
    func testALiftEndsWhenItsCategoryGoes() async throws {
        try await add()
        let editing = try edit(side(), on: "3")
        pickUp(editing)
        service.groups = #"[{"category_id":"1","category_name":"News"},{"category_id":"2","category_name":"Sport"},{"category_id":"4","category_name":"Films"}]"#
        await store.refresh(playlist.id)
        try await wait("the lift to end") { !editing.isCarrying }
        XCTAssertEqual(editing.boxID, rowID("4"), "The box is on the row that took its place")
        XCTAssertEqual(editing.canvas.box, editing.box)
        press(editing)
        XCTAssertEqual(hidden, ["4"])
    }

    /// Another profile has its own playlists, or none, with the panel open.
    func testAnotherProfileEndsWhatWasUnderWay() async throws {
        try await add()
        let side = side()
        let editing = try edit(side, on: "2")
        pickUp(editing)
        editing.move(.down)
        let mine = playlist.id
        profile = "two"
        XCTAssertTrue(store.playlists.isEmpty)
        try await wait("the rows to go") { editing.rows.isEmpty }
        XCTAssertFalse(editing.isCarrying)
        XCTAssertNil(editing.boxID)
        editing.press()
        editing.move(.down)
        side.disappeared()
        XCTAssertNil(side.editing)
        profile = "one"
        store.open(mine)
        try await wait("the list") { !self.order.isEmpty }
        XCTAssertEqual(order, ["1", "2", "3", "4"], "What was up is as it was")
    }

    func testThePageGoingLeavesNothingOpen() async throws {
        try await add()
        let side = side()
        let editing = try edit(side, on: "2")
        pickUp(editing)
        editing.move(.down)
        side.disappeared()
        XCTAssertNil(side.editing)
        XCTAssertEqual(order, ["1", "2", "3", "4"])
        side.appeared()
        side.openSidebar()
        side.holdSidebar(try row(category("2"), in: side))
        side.disappeared()
        XCTAssertNil(side.sidebarMenu)
        XCTAssertFalse(side.isSidebarOpen)
    }

    // MARK: VoiceOver

    func testVoiceOverPutsDownARowAndMovesByAStep() async throws {
        try await add()
        let side = side()
        let editing = try edit(side, on: "1")
        pickUp(editing)
        editing.move(.down)
        side.voiceOverChanged(true)
        XCTAssertFalse(editing.isCarrying)
        XCTAssertEqual(order, ["2", "1", "3", "4"], "It stays where it was carried to")
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .editRow(rowID("1")))
        XCTAssertTrue(editing.canMove(rowID("1"), by: -1))
        editing.move(rowID("1"), by: -1)
        XCTAssertEqual(order, ["1", "2", "3", "4"])
        XCTAssertFalse(editing.canMove(rowID("1"), by: -1))
        XCTAssertFalse(editing.canMove(rowID("4"), by: 1))
        side.focusChanged(to: .playlists(.editRow(rowID("3"))))
        XCTAssertEqual(editing.boxID, rowID("3"))
        editing.toggle(try XCTUnwrap(editing.rows.first { $0.id == rowID("3") }))
        XCTAssertEqual(hidden, ["3"])
        // On Done the drawn list has no box left behind for when it's back.
        XCTAssertNotNil(editing.canvas.box)
        editing.listedDone()
        XCTAssertNil(editing.canvas.box)
    }

    func testVoiceOverDoesTheMenusWorkWithoutAHold() async throws {
        try await add()
        let side = side()
        side.openSidebar()
        side.perform(.moveUp, on: try row(category("3"), in: side))
        XCTAssertEqual(order, ["1", "3", "2", "4"])
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .row(.section(category("3"))))
        side.perform(.hide, on: try row(category("3"), in: side))
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .row(.section(category("2"))))
        side.closeSidebar()
        side.openSidebar()
        side.choose(try row(category("4"), in: side))
        let item = try XCTUnwrap(side.feed.list.item(at: 0))
        side.perform(listed: .hideChannel, on: item)
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .list(try XCTUnwrap(side.feed.list.item(at: 0)).id))
        side.perform(listed: .hideChannel, on: try XCTUnwrap(side.feed.list.item(at: 0)))
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .sidebarButton, "The way out")
    }

    // MARK: Long lists, and the drawing

    func testAHeldDirectionGathersSpeedAndDrawsOnlyWhatsNear() async throws {
        fill(400)
        try await add()
        let editing = try edit(side())
        XCTAssertLessThan(editing.canvas.drawn.count, 20)
        var steps = 0
        for repeats in 0..<400 where editing.box != 400 {
            editing.move(.down, repeats: repeats)
            steps += 1
            XCTAssertLessThan(editing.canvas.drawn.count, 40)
        }
        XCTAssertEqual(editing.box, 400)
        XCTAssertLessThan(steps, 150)
        editing.move(.down)
        XCTAssertEqual(editing.box, 400, "It stops at the end")
        // The same with a row that's up.
        pickUp(editing)
        steps = 0
        for repeats in 0..<400 where editing.box != 1 {
            editing.move(.up, repeats: repeats)
            steps += 1
            XCTAssertLessThan(editing.canvas.drawn.count, 40)
        }
        XCTAssertLessThan(steps, 150)
        editing.select(isDown: true)
        XCTAssertEqual(order.first, "400")
        XCTAssertEqual(order.count, 400)
    }

    /// Every row on the way is made for a glide, so it never starts far off.
    func testAGlideStartsNearWhereItEnds() {
        XCTAssertEqual(TVLiveSidebarEditCanvas.near(0, from: 136_000, height: 888), 1_776)
        XCTAssertEqual(TVLiveSidebarEditCanvas.near(136_000, from: 0, height: 888), 134_224)
        XCTAssertEqual(TVLiveSidebarEditCanvas.near(500, from: 300, height: 888), 300)
    }

    func testTheBoxIsAlwaysInView() async throws {
        fill(60)
        try await add()
        let editing = try edit(side(), on: "30"), canvas = editing.canvas
        func isInView() -> Bool {
            guard let box = canvas.box else { return false }
            let row = canvas.frame(ofRow: box).offsetBy(dx: 0, dy: -canvas.offset)
            return row.minY >= 0 && row.maxY <= canvas.bounds.height
        }
        XCTAssertTrue(isInView(), "It opens on the row that was held")
        XCTAssertEqual(canvas.frame(ofRow: try XCTUnwrap(canvas.box)).midY - canvas.offset, canvas.bounds.height / 2, accuracy: 1)
        for _ in 0..<40 {
            editing.move(.down)
            XCTAssertTrue(isInView())
        }
        for _ in 0..<70 {
            editing.move(.up)
            XCTAssertTrue(editing.isOnDone || isInView())
        }
        XCTAssertEqual(canvas.offset, 0)
        XCTAssertFalse(editing.isScrolled)
    }

    func testTheMenuStandsBesideItsRowAndOnTheScreen() {
        let height = TVLiveChannelMenu.height(rows: 3, groups: 2)
        XCTAssertEqual(TVLiveSidebarMenu.leading, 536)
        XCTAssertEqual(TVLiveSidebarMenu.top(row: 632, height: height), 620)
        XCTAssertEqual(TVLiveSidebarMenu.top(row: 1000, height: height), 1040 - height)
        XCTAssertEqual(TVLiveSidebarMenu.top(row: 20, height: height), 40)
    }

    /// The rule for a row that has gone, by itself.
    func testWhoTakesARowsPlace() {
        let old: [(id: Int, isCategory: Bool)] = [(0, false), (1, true), (2, true), (3, true), (10, false), (11, true)]
        func heir(_ place: Int, _ gone: Set<Int>) -> Int? {
            TVLiveSidebarEditing.heir(of: place, in: old, among: Set(old.map(\.id)).subtracting(gone))
        }
        XCTAssertEqual(heir(1, [1]), 2)
        XCTAssertEqual(heir(1, [1, 2]), 3)
        XCTAssertEqual(heir(3, [3]), 2, "Not the next playlist")
        XCTAssertEqual(heir(2, [1, 2, 3]), 0)
        XCTAssertEqual(heir(0, [0, 1, 2, 3]), nil)
        XCTAssertEqual(heir(9, []), nil)
    }
}
#endif
