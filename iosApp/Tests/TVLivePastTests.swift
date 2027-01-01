#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// Past Programmes on Apple TV's Live page, over a stand-in service: what the
/// hold menu offers, where the one box goes, what Back does in each place, and
/// what's left of it when its channel goes. And the sums and words of the
/// timeline at full screen.
@MainActor
final class TVLivePastTests: XCTestCase {
    private typealias Direction = LivePlaylistGuideNavigation.Direction
    private typealias Place = TVLivePastText.Place

    private var standIn: LivePageStandIn!
    private var service: PastService!
    private var saved: Data?
    private var passwords: [String: String] = [:]
    private var folder: URL!
    private var store: LivePlaylistStore!
    private var playlist: LivePlaylist!
    private var pressed: [LivePastProgramme] = []
    private var topBar = 0
    /// What's on now, as the player's guide has it.
    private var onNow: LiveProgramme?

    override func setUp() async throws {
        standIn = LivePageStandIn()
        service = PastService()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("TVLivePastTests-" + UUID().uuidString)
        saved = nil
        passwords = [:]
        pressed = []
        topBar = 0
        onNow = nil
        store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server", profile: "one") }, client: service.client, disk: LivePlaylistDiskCache(folder: folder),
            load: { [weak self] _ in self?.saved }, save: { [weak self] data, _ in self?.saved = data },
            password: { [weak self] in self?.passwords[$0] },
            savePassword: { [weak self] password, id in
                self?.passwords[id] = password
                return self != nil
            },
            removePassword: { [weak self] in self?.passwords[$0] = nil }, library: { [] }
        ))
        playlist = try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"))
    }

    override func tearDown() async throws {
        standIn.cleanUp()
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(_ what: String, for condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting for \(what)", file: file, line: line)
        throw CancellationError()
    }

    private func page() -> TVLiveModel {
        let page = TVLiveModel(isRightToLeft: false, store: standIn.store, catalogue: standIn.catalogue)
        page.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        page.onTopBar = { [unowned self] in self.topBar += 1 }
        page.secondBackWait = nil
        addTeardownBlock { @MainActor in page.disappeared() }
        page.appeared()
        page.guideFocusChanged(true)
        return page
    }

    /// The playlist's guide, with a live player that asks for a stream and
    /// never hears back.
    private func side(on page: TVLiveModel) throws -> TVLivePlaylists {
        let side = TVLivePlaylists(page: page, store: store, library: standIn.store)
        side.feed.canvas.frame = CGRect(origin: .zero, size: TVLiveModel.canvasFrame.size)
        side.onTopBar = { [unowned self] in self.topBar += 1 }
        side.say = { _ in }
        side.pressPast = { [unowned self] programme, _ in self.pressed.append(programme) }
        let store = try XCTUnwrap(store)
        let own = LivePlayback(timetable: .init(channels: { [] }, on: { _, _ in nil }, after: { _ in nil }, couldNotPlay: { _ in })) { PlayerViewModel() }
        let playback = LiveBroadcastPlayback(feed: .init(
            streams: { _ in
                try? await Task.sleep(for: .seconds(60))
                return []
            },
            programme: { [weak self] _, date in self?.onNow.flatMap { $0.isOn(at: date) ? $0 : nil } },
            reach: { store.reach(of: $0) },
            archive: { _, _ in
                try? await Task.sleep(for: .seconds(60))
                return []
            }
        ), own: { own }) { $0.controller.setMuted(true) }
        side.broadcasts = playback
        addTeardownBlock { @MainActor in
            playback.stop()
            side.disappeared()
        }
        side.appeared()
        if side.zone == .own {
            side.openSidebar()
            side.choose(try XCTUnwrap(side.sidebar.rows.first { $0.section == .playlist(id: playlist.id) }))
        }
        XCTAssertEqual(side.zone, .guide)
        return side
    }

    private func name(_ side: TVLivePlaylists) -> String? { side.focus.flatMap { side.feed.list.item(at: $0.row) }.map(\.name) }

    /// Opens Past Programmes from the focused channel's menu.
    @discardableResult
    private func open(_ side: TVLivePlaylists) throws -> TVLivePastList {
        side.hold()
        side.perform(.pastProgrammes, on: try XCTUnwrap(side.menu).item)
        XCTAssertEqual(side.zone, .past)
        let list = try XCTUnwrap(side.past)
        list.canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 524)
        list.canvas.layoutIfNeeded()
        return list
    }

    private func opened(_ side: TVLivePlaylists) async throws -> TVLivePastList {
        let list = try open(side)
        try await wait("the list") { list.past.state == .listed && !list.rows.isEmpty }
        return list
    }

    private func broadcast(_ stream: Int) throws -> LiveBroadcast {
        try XCTUnwrap(store.broadcasts(in: .playlist(id: playlist.id)).first { $0.streamID == stream })
    }

    // MARK: The hold menu

    func testTheMenuOffersThePastOnlyOnAChannelThatHasOne() async throws {
        let side = try side(on: page())
        XCTAssertEqual(name(side), "Harbour One")
        side.hold()
        XCTAssertEqual(side.menu?.actions, [[.pastProgrammes], [.addToFavourites, .addToGroup, .rename, .hideChannel]], "Nobody knows when what's on began")
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .menu(.pastProgrammes))
        side.back()
        XCTAssertEqual(side.zone, .menu, "The guide's Back does nothing under it")
        side.closeMenu()

        onNow = LiveProgramme(channelID: try broadcast(1).id, start: .now - 1_800, end: .now + 1_800,
                              title: LiveTitle(id: "ferry", kind: .movie, title: "Tides Tonight"), episode: nil)
        side.hold()
        XCTAssertEqual(side.menu?.actions.first, [.startOver, .pastProgrammes])
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .menu(.startOver))
        side.closeMenu()

        side.move(Direction.down)
        XCTAssertEqual(name(side), "Lantern")
        side.hold()
        XCTAssertEqual(side.menu?.actions, [[.addToFavourites, .addToGroup, .rename, .hideChannel]], "A channel with no past is as it was")
        side.closeMenu()
    }

    /// Back to Live is there for the channel that's behind, and the menu's rows
    /// stay as they were while it's open.
    func testBackToLiveIsOfferedOnTheChannelThatsBehind() async throws {
        let side = try side(on: page())
        let channel = try broadcast(1)
        let start = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 / 3_600).rounded(.down) * 3_600 - 7_200)
        side.broadcasts.press(LivePastProgramme(start: start, end: start + 3_600, title: "Night Ferry", overview: nil), on: channel)
        XCTAssertEqual(side.broadcasts.player?.isInPast, true)
        side.hold()
        XCTAssertEqual(side.menu?.actions.first?.last, .backToLive)
        side.broadcasts.stop()
        XCTAssertEqual(side.menu?.actions.first?.last, .backToLive, "No row goes from under the remote")
        side.perform(.backToLive, on: try XCTUnwrap(side.menu).item)
        XCTAssertNil(side.broadcasts.channelID, "It's no longer what plays, so nothing starts")
        XCTAssertEqual(side.zone, .guide)
        side.move(Direction.down)
        side.hold()
        XCTAssertEqual(side.menu?.actions.count, 1)
        side.closeMenu()
    }

    // MARK: The list

    func testTheListHasTheRemoteUntilBackReturnsToItsChannel() async throws {
        let page = page(), side = try side(on: page)
        let box = side.focus
        let list = try open(side)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .past)
        XCTAssertNil(side.feed.canvas.focus, "There's only ever one box")
        XCTAssertFalse(side.isOnFirstStop)
        try await wait("the list") { list.past.state == .listed && !list.rows.isEmpty }
        XCTAssertEqual(list.box, 0)
        XCTAssertEqual(list.rows[0].programme?.title, "Night Ferry", "The newest first")
        XCTAssertEqual(side.subject, .past(list.item, .programme(try XCTUnwrap(list.rows[0].programme))))
        XCTAssertEqual(side.defaultTarget(voiceOver: true), .pastRow(list.rows[0].id))

        // The guide hears nothing, and there's no way out at either end.
        side.move(Direction.down)
        side.hold()
        side.openSidebar()
        XCTAssertEqual(side.focus, box)
        XCTAssertEqual(side.zone, .past)
        side.movePast(.up)
        side.movePast(.left)
        side.movePast(.right)
        XCTAssertEqual(list.box, 0)
        side.movePast(.down)
        XCTAssertEqual(list.box, 1)
        XCTAssertEqual(list.canvas.box, 1)
        XCTAssertEqual(side.subject, .past(list.item, .programme(try XCTUnwrap(list.rows[1].programme))))

        side.back()
        XCTAssertEqual(side.zone, .guide)
        XCTAssertNil(side.past)
        XCTAssertEqual(side.focus, box)
        XCTAssertEqual(side.feed.canvas.focus, box)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .guide)
        XCTAssertEqual(topBar, 0, "Back in the list only closes it")
    }

    /// Back in the list is never the first of two.
    func testTwoQuickBacksStillGoUpFromTheGuide() async throws {
        let page = page(), side = try side(on: page)
        page.secondBackWait = .seconds(5)
        side.back()
        _ = try await opened(side)
        side.back()
        XCTAssertEqual(side.zone, .guide)
        side.back()
        XCTAssertEqual(topBar, 0)
        side.back()
        XCTAssertEqual(topBar, 1)
    }

    func testAPressPlaysWhatWasKept() async throws {
        let side = try side(on: page())
        let list = try await opened(side)
        side.selectPast()
        XCTAssertEqual(pressed.map(\.title), ["Night Ferry"])
        let gone = try XCTUnwrap(list.rows.firstIndex { $0.programme?.isKept == false })
        for _ in 0..<gone { side.movePast(.down) }
        XCTAssertEqual(list.box, gone)
        side.selectPast()
        XCTAssertEqual(pressed.count, 1, "The service says it hasn't got that one")
        let hour = try XCTUnwrap(list.rows.first { $0.programme?.title == nil && $0.id != .status })
        side.press(listedPast: hour.id)
        XCTAssertEqual(pressed.last?.start, hour.programme?.start, "An hour nothing is known about still plays")
    }

    func testWhatsPlayingIsMarkedAndTheListOpensOnIt() async throws {
        let side = try side(on: page())
        var list = try await opened(side)
        XCTAssertNil(list.playing)
        let wanted = try XCTUnwrap(list.rows[3].programme)
        side.broadcasts.press(wanted, among: list.programmes, on: list.channel)
        side.playbackChanged()
        XCTAssertEqual(list.playing, 3)
        XCTAssertEqual(list.canvas.playing, 3)
        side.back()
        list = try await opened(side)
        XCTAssertEqual(list.box, 3)
        side.broadcasts.stop()
        side.playbackChanged()
        XCTAssertNil(list.playing)
    }

    func testAListThatCouldntBeReadHasTryAgain() async throws {
        service.tableStatus = 503
        let side = try side(on: page())
        let list = try open(side)
        XCTAssertNil(list.box)
        side.selectPast()
        try await wait("the failure") { list.rows.first?.id == .status }
        XCTAssertEqual(list.box, 0)
        XCTAssertEqual(list.rows[0].words, "Try Again")
        XCTAssertGreaterThan(list.rows.count, 1, "The hours may still play")
        XCTAssertEqual(list.sections.first?.day, nil)
        service.tableStatus = 200
        side.selectPast()
        XCTAssertEqual(pressed, [])
        try await wait("the list") { list.past.state == .listed && list.rows.first?.id != .status }
        XCTAssertEqual(list.box, 0)
        XCTAssertEqual(list.rows[0].programme?.title, "Night Ferry")
    }

    /// Even with an older one playing.
    func testTryAgainGoesToTheNewest() async throws {
        service.tableStatus = 503
        let side = try side(on: page()), list = try open(side)
        try await wait("the failure") { list.rows.first?.id == .status && list.rows.count > 4 }
        side.broadcasts.press(try XCTUnwrap(list.rows[4].programme), among: list.programmes, on: list.channel)
        side.playbackChanged()
        XCTAssertEqual(list.playing, 4)
        while try XCTUnwrap(list.box) > 0 { list.move(-1) }
        service.tableStatus = 200
        side.selectPast()
        try await wait("the list") { list.past.state == .listed && list.rows.first?.id != .status }
        XCTAssertEqual(list.box, 0)
    }

    // MARK: When its channel goes

    /// As another device hides it: the list closes, and the box is on the
    /// channel that took its place.
    func testTheListClosesWhenItsChannelGoes() async throws {
        let side = try side(on: page())
        let list = try await opened(side)
        XCTAssertNotNil(store.hideChannel(list.channel.id, named: list.item.name))
        try await wait("the list to close") {
            side.timePassed()
            return side.zone == .guide
        }
        XCTAssertNil(side.past)
        XCTAssertEqual(name(side), "Lantern")
        XCTAssertEqual(side.feed.canvas.focus, side.focus)
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .guide)
    }

    func testTheListClosesWhenTheChannelNoLongerKeepsItsPast() async throws {
        let side = try side(on: page())
        _ = try await opened(side)
        service.keeps = false
        await store.refresh(playlist.id)
        try await wait("the list to close") {
            side.timePassed()
            return side.zone == .guide
        }
        XCTAssertEqual(name(side), "Harbour One")
        side.hold()
        XCTAssertEqual(side.menu?.actions.count, 1)
        side.closeMenu()
    }

    func testAnotherSectionOrLeavingLiveClosesTheList() async throws {
        let page = page(), side = try side(on: page)
        _ = try await opened(side)
        side.sidebar.choose(.favourites)
        side.sectionChanged()
        XCTAssertNil(side.past)
        XCTAssertEqual(side.zone, .guide)
        side.sidebar.choose(.playlist(id: playlist.id))
        side.sectionChanged()
        _ = try await opened(side)
        side.disappeared()
        XCTAssertNil(side.past)
        XCTAssertEqual(side.zone, .guide)
        side.appeared()
        XCTAssertEqual(name(side), "Harbour One")
        XCTAssertEqual(side.defaultTarget(voiceOver: false), .guide)
    }

    // MARK: Drawing

    /// A held arrow through two weeks gathers speed, keeps its box in view and
    /// never draws more than is near.
    func testHoldingThroughALongListDrawsOnlyWhatsNear() {
        let canvas = TVLivePastCanvas(mirrored: false)
        canvas.frame = CGRect(x: 0, y: 0, width: 1860, height: 524)
        let start = Date(timeIntervalSince1970: 1_799_000_000)
        let rows = (0..<700).map { place in
            let programme = LivePastProgramme(start: start - Double(place) * 1_800, end: start - Double(place - 1) * 1_800, title: "Tide \(place)", overview: nil)
            return TVLivePastList.Row(id: .programme(programme.start), programme: programme)
        }
        let sections = (0..<14).map { TVLivePastCanvas.Section(title: "Day \($0)", rows: ($0 * 50)..<(($0 + 1) * 50)) }
        var box = 0, steps = 0
        func show() { canvas.show(rows, sections: sections, filler: "Harbour One", notice: nil, box: box, playing: nil, animated: true) }
        show()
        canvas.layoutIfNeeded()
        for direction in [1, -1] {
            for repeats in 0..<400 {
                let next = min(max(0, box + direction * LivePlaylistGuideNavigation.stride(repeats: repeats, count: rows.count)), rows.count - 1)
                if next == box { break }
                box = next
                steps += 1
                show()
                XCTAssertLessThan(canvas.drawn.count, 12)
                XCTAssertTrue(canvas.drawn.contains(rows[box].id))
                let row = canvas.frame(ofRow: box).offsetBy(dx: 0, dy: TVLivePastCanvas.topInset - canvas.offset)
                XCTAssertGreaterThanOrEqual(row.minY, TVLivePastCanvas.topInset)
                XCTAssertLessThanOrEqual(row.maxY, TVLivePastCanvas.topInset + TVLivePastCanvas.sight)
            }
            XCTAssertEqual(box, direction > 0 ? 699 : 0)
        }
        XCTAssertLessThan(steps, 400, "It gathers speed")
        XCTAssertEqual(canvas.offset, 0)
    }

    func testADaysHeadingStaysWhileItsProgrammesShow() {
        // It goes up with its first row, waits at the top and leaves with the last.
        XCTAssertEqual(TVLivePastCanvas.headingTop(first: 400, last: 1_000, offset: 0), 400)
        XCTAssertEqual(TVLivePastCanvas.headingTop(first: 400, last: 1_000, offset: 600), 0)
        XCTAssertEqual(TVLivePastCanvas.headingTop(first: 400, last: 1_000, offset: 1_030), -30)
    }

    // MARK: Words

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        calendar.locale = Locale(identifier: "en_AU")
        return calendar
    }

    func testDaysAreNamedByTheViewersCalendar() throws {
        // Friday 1 January 2027, 8:24 pm in Sydney.
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 20, minute: 24)))
        func before(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now)! }
        XCTAssertEqual(TVLivePastText.heading(now, now: now, calendar: calendar), "Earlier Today")
        XCTAssertEqual(TVLivePastText.heading(before(1), now: now, calendar: calendar), "Yesterday")
        XCTAssertTrue(TVLivePastText.heading(before(2), now: now, calendar: calendar).contains("30"))
        XCTAssertNil(TVLivePastText.day(now, now: now, calendar: calendar))
        XCTAssertEqual(TVLivePastText.day(before(1), now: now, calendar: calendar), "Yesterday")
        XCTAssertFalse(try XCTUnwrap(TVLivePastText.day(before(6), now: now, calendar: calendar)).contains("26"))
        XCTAssertTrue(try XCTUnwrap(TVLivePastText.day(before(7), now: now, calendar: calendar)).contains("25"), "Last Friday, not today")
    }

    func testTheCaptionSaysHowFarBehind() {
        let now = Date(timeIntervalSince1970: 1_799_000_000)
        func words(_ behind: TimeInterval, isLive: Bool = false, past: Bool, isPaused: Bool = false, left: TimeInterval? = nil) -> String? {
            let standing = LiveStanding(moment: now - behind, now: now, isLive: isLive, reach: past ? 86_400 : nil)
            return Place(standing: standing, start: now - 3_000, end: now + 600, isPaused: isPaused, left: left).words
        }
        XCTAssertNil(words(0, isLive: true, past: true))
        XCTAssertNil(words(1, past: true, isPaused: true))
        XCTAssertEqual(words(16 * 60 + 40, past: true), "16m behind live")
        XCTAssertEqual(words(360, past: true, isPaused: true), "6m behind live")
        XCTAssertEqual(words(360, past: false, isPaused: true), "6m held")
        XCTAssertEqual(words(360, past: false), "6m behind live")
        XCTAssertEqual(words(900, past: false, isPaused: true, left: 720), "12m held, then live")
        XCTAssertEqual(words(900, past: false, left: 300), "5m left, then live")
        // One that has ended says when it was on.
        let past = Place(standing: LiveStanding(moment: now - 7_000, now: now, isLive: false, reach: 86_400), start: now - 7_200, end: now - 3_600, isPaused: false)
        XCTAssertTrue(past.words?.hasSuffix(LiveGuideText.time(now - 7_200)) == true)
        XCTAssertTrue(past.isBehind)
        XCTAssertTrue(past.spoken.hasPrefix(LiveGuideText.time(now - 7_000)))
        XCTAssertTrue(past.spoken.contains("1 hour"))
    }

    func testTheTimelineFillsToWhatHasBeenBroadcast() {
        let start = Date(timeIntervalSince1970: 1_799_000_000)
        func line(_ moment: TimeInterval, _ now: TimeInterval) -> LiveBroadcastTVLine {
            .init(start: start, end: start + 1_000, moment: start + moment, now: start + now)
        }
        XCTAssertEqual(line(250, 500).reached, 0.25)
        XCTAssertEqual(line(250, 500).aired, 0.5)
        XCTAssertEqual(line(600, 500).reached, 0.5, "Never past what has been broadcast")
        XCTAssertEqual(line(250, 9_000).aired, 1)
        XCTAssertEqual(line(-40, 500).reached, 0)
        XCTAssertEqual(LiveBroadcastTVLine(start: start, end: start, moment: start, now: start).aired, 0)
    }
}

/// An Xtream service with one channel that keeps a week and one that keeps
/// nothing. Its table has three programmes before what's on.
private final class PastService: @unchecked Sendable {
    private let lock = NSLock()
    private var _tableStatus = 200, _keeps = true

    /// What its past tables are answered with.
    var tableStatus: Int { get { lock.withLock { _tableStatus } } set { lock.withLock { _tableStatus = newValue } } }
    var keeps: Bool { get { lock.withLock { _keeps } } set { lock.withLock { _keeps = newValue } } }

    var client: XtreamClient {
        XtreamClient(send: { [self] request in
            let items = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true)?.queryItems } ?? []
            let action = items.first { $0.name == "action" }?.value ?? ""
            if action == "get_simple_data_table", tableStatus != 200 { return (Data(), tableStatus) }
            return (Data(answer(action).utf8), 200)
        }, wait: { _ in })
    }

    private func answer(_ action: String) -> String {
        let now = Int(Date.now.timeIntervalSince1970)
        switch action {
        case "": return #"{"user_info":{"auth":1,"status":"Active","exp_date":"1900000000","max_connections":"1","allowed_output_formats":["ts"]}}"#
        case "get_live_categories": return #"[{"category_id":"1","category_name":"Docks"}]"#
        case "get_live_streams":
            return #"[{"stream_id":1,"name":"Harbour One","category_id":"1","tv_archive":\#(keeps ? 1 : 0),"tv_archive_duration":7},{"stream_id":2,"name":"Lantern","category_id":"1","tv_archive":0}]"#
        case "get_simple_data_table":
            let hour = now / 3_600 * 3_600
            let shows = [("Night Ferry", 1, 1), ("Slow Boat to Nowhere", 2, 0), ("Kettle & Rope", 3, 1)].map { title, ago, kept in
                #"{"title":"\#(title)","start_timestamp":\#(hour - ago * 3_600),"stop_timestamp":\#(hour - (ago - 1) * 3_600),"has_archive":\#(kept)}"#
            }
            return #"{"epg_listings":[\#(shows.reversed().joined(separator: ","))]}"#
        default: return "[]"
        }
    }
}
#endif
