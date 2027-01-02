#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// Live's playlists on iPhone, iPad and iPhone Duo: that the page is exactly
/// today's without one, the sidebar's motion to the design's own measures,
/// and that a list of 50,000 channels only ever has a few rows.
@MainActor
final class LiveTouchPlaylistsTests: XCTestCase {
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting: \(what)")
    }

    private func window(_ size: CGSize, root: UIViewController) async throws -> UIWindow {
        let window = UIWindow(windowScene: try await TestWindowScene.connected())
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = root
        window.isHidden = false
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        return window
    }

    // MARK: With no playlist

    private struct PlaylistSaved: Error, CustomStringConvertible {
        let description = "A playlist is saved on this device. This test is for a viewer with none, and stops before it could reach the playlist's service."
    }

    /// A test that puts the real Live page or its sidebar on screen works
    /// from the playlists saved on the device, and the page asks their
    /// service as it appears. With one saved the test fails here, before it
    /// makes anything: no test may ever reach a real service. Looking only
    /// reads what's saved.
    private func stopIfAPlaylistIsSaved() throws {
        guard LivePlaylistStore.shared.playlists.isEmpty else { throw PlaylistSaved() }
    }

    /// The Live page as it was before playlists: `LivePage`'s body without
    /// the two wrappers.
    private struct TodaysLivePage: View {
        @State var desk = LiveDesk()

        var body: some View {
            LivePlayerHost {
                GeometryReader { proxy in
                    if proxy.size.width >= LivePage.wideWidth {
                        LiveWidePage(desk: desk)
                    } else {
                        LivePhonePage(desk: desk)
                    }
                }
                .liveSheets($desk.sheet, flight: desk.flight) { desk.reveal($0) }
            }
        }
    }

    /// Every view under a page: its class, where it is, whether it takes
    /// touches, and the gestures and interactions on it.
    private func tree(_ view: UIView, depth: Int = 0) -> [String] {
        let frame = view.frame
        let place = "\(Int(frame.minX.rounded())),\(Int(frame.minY.rounded())) \(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
        let gestures = (view.gestureRecognizers ?? []).map { String(describing: type(of: $0)) }.sorted().joined(separator: ",")
        let interactions = view.interactions.map { String(describing: type(of: $0)) }.sorted().joined(separator: ",")
        // The root is named after the page it was given.
        let name = depth == 0 ? "root" : String(describing: type(of: view))
        let line = String(repeating: " ", count: depth) + "\(name) [\(place)] touch:\(view.isUserInteractionEnabled) hidden:\(view.isHidden) g:[\(gestures)] i:[\(interactions)]"
        return [line] + view.subviews.flatMap { tree($0, depth: depth + 1) }
    }

    func testWithNoPlaylistThePageIsTodaysViewForViewAndGestureForGesture() async throws {
        try stopIfAPlaylistIsSaved()
        for size in [CGSize(width: 402, height: 874), CGSize(width: 1000, height: 800), CGSize(width: 669, height: 951)] {
            let new = try await window(size, root: UIHostingController(rootView: LivePage().environment(AppRouter())))
            let old = try await window(size, root: UIHostingController(rootView: TodaysLivePage().environment(AppRouter())))
            try await Task.sleep(for: .milliseconds(600))
            new.layoutIfNeeded()
            old.layoutIfNeeded()
            let newTree = tree(try XCTUnwrap(new.rootViewController?.view))
            let oldTree = tree(try XCTUnwrap(old.rootViewController?.view))
            XCTAssertGreaterThan(oldTree.count, 3, "The page drew nothing to compare")
            XCTAssertEqual(newTree, oldTree, "\(size)")
            new.isHidden = true
            old.isHidden = true
        }
    }

    func testWithNoPlaylistNothingOfTheSidebarExists() async throws {
        try stopIfAPlaylistIsSaved()
        let page = try await window(CGSize(width: 402, height: 874), root: UIHostingController(rootView: LivePage().environment(AppRouter())))
        try await Task.sleep(for: .milliseconds(300))
        // The page never said where its guide is, so the shell draws nothing.
        XCTAssertNil(LiveTouchSidebarStage.shared.page)
        XCTAssertNil(LiveTouchSidebarStage.shared.controller)
        let layer = try await window(CGSize(width: 402, height: 874), root: UIHostingController(rootView: LiveTouchSidebarLayer()))
        try await Task.sleep(for: .milliseconds(200))
        let views = tree(try XCTUnwrap(layer.rootViewController?.view))
        XCTAssertEqual(views.count, 1, "The sidebar's layer made views: \(views)")
        // The page's guide is the one a playlist has, with nothing of a
        // playlist's own in it.
        XCTAssertFalse(tree(try XCTUnwrap(page.rootViewController?.view)).contains { $0.contains("LiveTouchSidebar") || $0.contains("LiveBroadcast") })
    }

    func testWithNoPlaylistAChannelsMenuIsExactlyAsItWas() async throws {
        try stopIfAPlaylistIsSaved()
        let channel = LiveChannel(source: .series(id: "one"), sourceName: "Blockbusters", seed: 1, anchor: .now)
        XCTAssertNil(LiveFavouriteMark.menu(for: channel))
        let menu = LiveChannelMenu.uiMenu(for: channel, onEdit: {})
        let sections = LiveChannelMenu.sections(for: channel)
        XCTAssertEqual(menu.children.count, sections.count)
        let titles = menu.children.compactMap { ($0 as? UIMenu)?.children.map(\.title) }
        XCTAssertEqual(titles, sections.map { $0.map(\.title) })
        XCTAssertFalse(titles.joined().contains(LiveFavouriteMark.addTitle))
    }

    // MARK: The sidebar and its page

    /// When the first playlist arrives, and when one layout takes over from
    /// another, two pages are there for a moment. Whichever stays keeps the
    /// sidebar, whatever order they came and went in.
    func testTheSidebarStaysWithThePageThatStays() {
        let stage = LiveTouchSidebarStage()
        let phone = LiveTouchSidebarStage.Page(leading: 0, guideTop: 300, rowsTop: 350, isWide: false)
        let wide = LiveTouchSidebarStage.Page(leading: 0, guideTop: 240, rowsTop: 280, isWide: true)
        let first = UUID(), second = UUID()
        stage.show(phone, from: first)
        stage.show(wide, from: second)
        XCTAssertEqual(stage.page, wide)
        // The newer one goes, and the older is still showing.
        stage.leave(second)
        XCTAssertEqual(stage.page, phone)
        stage.show(wide, from: second)
        // The older one goes.
        stage.leave(first)
        XCTAssertEqual(stage.page, wide)
        // A page says where it is again as its guide moves.
        stage.show(phone, from: second)
        XCTAssertEqual(stage.page, phone)
        stage.leave(second)
        XCTAssertNil(stage.page)
        // One that's long gone changes nothing.
        stage.leave(first)
        XCTAssertNil(stage.page)
    }

    // MARK: The sidebar's motion

    private func metrics(_ size: CGSize = CGSize(width: 402, height: 874), isWide: Bool = false, leading: CGFloat = 0) -> LiveTouchSidebarMetrics {
        LiveTouchSidebarMetrics(size: size, leading: leading, safeTop: 62, guideTop: 300, rowsTop: 350, isWide: isWide, isPhone: !isWide)
    }

    func testThePanelIsTheDesignsOnEachDevice() {
        let phone = metrics()
        XCTAssertEqual(phone.panel, CGRect(x: 6, y: 6, width: 312, height: 862))
        XCTAssertEqual(phone.radius, 49)
        XCTAssertEqual(phone.contentTop, 58)
        XCTAssertEqual(phone.grabber.size, CGSize(width: 6, height: 72))
        XCTAssertEqual(phone.grabber.minX, 2)
        // A finger has 32 points of it, all inside the page's margin.
        XCTAssertEqual(phone.hitArea(around: phone.grabber).minX, 0)
        XCTAssertEqual(phone.hitArea(around: phone.grabber).width, 32)
        XCTAssertGreaterThan(phone.hitArea(around: phone.grabber).height, 72)
        // Centred on the guide's rows, clear of the tab bar under them.
        XCTAssertEqual(phone.grabber.midY, 350 + (874 - 350 - 90) / 2, accuracy: 1)
        let pad = LiveTouchSidebarMetrics(size: CGSize(width: 1376, height: 1032), leading: 0, safeTop: 24, guideTop: 240, rowsTop: 280, isWide: true, isPhone: false)
        XCTAssertEqual(pad.panel, CGRect(x: 8, y: 8, width: 320, height: 1016))
        XCTAssertEqual(pad.radius, 30)
        XCTAssertEqual(pad.grabber.minX, 3)
        let duo = LiveTouchSidebarMetrics(size: CGSize(width: 951, height: 669), leading: 0, safeTop: 24, guideTop: 240, rowsTop: 280, isWide: true, isPhone: true)
        XCTAssertEqual(duo.panel.width, 300)
        XCTAssertEqual(duo.radius, 30)
        // Beside the Duo's strip, and in a narrow window, it still fits.
        let strip = metrics(CGSize(width: 466, height: 678), leading: 84)
        XCTAssertEqual(strip.panel.minX, 90)
        XCTAssertEqual(strip.grabber.minX, 86)
        XCTAssertEqual(strip.edge.minX, 84)
        XCTAssertEqual(strip.hitArea(around: strip.grabber).minX, 84)
        let narrow = metrics(CGSize(width: 320, height: 700))
        XCTAssertLessThanOrEqual(narrow.panel.maxX, 320 - 44)
    }

    func testTheGlassIsTheGrabberClosedAndThePanelOpen() {
        let metrics = metrics()
        let closed = LiveTouchSidebarFrame(metrics, p: 0)
        XCTAssertEqual(closed.glass, metrics.grabber)
        XCTAssertEqual(closed.grabber, metrics.grabber)
        XCTAssertEqual(closed.glassOpacity, 0)
        XCTAssertEqual(closed.contentOpacity, 0)
        XCTAssertEqual(closed.shadowOpacity, 0)
        let open = LiveTouchSidebarFrame(metrics, p: 1)
        XCTAssertEqual(open.glass, metrics.panel)
        XCTAssertEqual(open.radius, metrics.radius)
        XCTAssertEqual(open.contentOpacity, 1)
        XCTAssertEqual(open.contentShift, 0)
        // The grabber rests just inside the open panel, to be dragged back.
        XCTAssertEqual(open.grabber.maxX, metrics.panel.maxX - 4.5, accuracy: 0.01)
    }

    func testItIsATallPillBeforeItIsWide() {
        let metrics = metrics()
        let part = LiveTouchSidebarFrame(metrics, p: 0.3)
        // A third of the way across, it's already most of its height.
        XCTAssertLessThan(part.glass.width, metrics.panel.width * 0.35)
        XCTAssertGreaterThan(part.glass.height, metrics.panel.height * 0.85)
        // Its corners grow with it, never rounder than a capsule, and are the
        // panel's own by the time it's as tall.
        for p in stride(from: CGFloat(0), through: 1, by: 0.05) {
            let frame = LiveTouchSidebarFrame(metrics, p: p)
            XCTAssertLessThanOrEqual(frame.radius, frame.glass.width / 2 + 0.001)
        }
        XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: 0).radius, metrics.grabber.width / 2, accuracy: 0.01)
        XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: 0.3).radius, 3 + (49 - 3) * 0.48, accuracy: 0.01)
        XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: 0.63).radius, metrics.radius, accuracy: 0.01)
        XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: 0.62).glass.height, metrics.panel.height, accuracy: 0.01)
        // The contents come in between 0.42 and 0.9, and never before.
        XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: 0.4).contentOpacity, 0)
        XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: 0.9).contentOpacity, 1, accuracy: 0.001)
        // Width follows the finger in a straight line.
        let travel = metrics.travel
        for p in [0.1, 0.25, 0.5, 0.8] as [CGFloat] {
            XCTAssertEqual(LiveTouchSidebarFrame(metrics, p: p).glass.width, metrics.grabber.width + travel * p, accuracy: 0.01)
        }
    }

    /// The design's own measures of the mock-up on iPhone: 40% at 86 ms, 92%
    /// at 236 ms, there by about 385 ms.
    func testTheSpringOpensAsTheDesignMeasured() {
        var spring = LiveTouchSidebarSpring(p: 0, velocity: 0, target: 1)
        var at: [Int: CGFloat] = [:]
        var furthest: CGFloat = 0
        for frame in 1...120 {
            spring.advance(by: 1.0 / 120)
            furthest = max(furthest, spring.p)
            at[frame] = spring.p
        }
        XCTAssertEqual(try XCTUnwrap(at[10]), 0.40, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(at[28]), 0.92, accuracy: 0.03)
        XCTAssertEqual(try XCTUnwrap(at[46]), 1, accuracy: 0.02)
        // It settles a hair past open, and no further.
        XCTAssertLessThan(furthest, 1.02)
        XCTAssertTrue(spring.isSettled)
        XCTAssertEqual(spring.p, 1)
    }

    func testClosingNeverBounces() {
        var spring = LiveTouchSidebarSpring(p: 1, velocity: 0, target: 0)
        var lowest: CGFloat = 1
        for _ in 1...180 {
            spring.advance(by: 1.0 / 120)
            lowest = min(lowest, spring.p)
        }
        XCTAssertGreaterThanOrEqual(lowest, 0)
        XCTAssertEqual(spring.p, 0)
        // A dropped frame can't throw it.
        var rough = LiveTouchSidebarSpring(p: 0, velocity: 0, target: 1)
        for _ in 1...30 { rough.advance(by: 0.25) }
        XCTAssertEqual(rough.p, 1)
    }

    func testADragSettlesByWhereItIsAndItsSpeed() {
        XCTAssertEqual(LiveTouchSidebarSpring.target(p: 0.6, velocity: 0), 1)
        XCTAssertEqual(LiveTouchSidebarSpring.target(p: 0.4, velocity: 0), 0)
        // A flick opens it from nearly closed, and closes it from nearly open.
        XCTAssertEqual(LiveTouchSidebarSpring.target(p: 0.15, velocity: 3), 1)
        XCTAssertEqual(LiveTouchSidebarSpring.target(p: 0.85, velocity: -3), 0)
        // One to one with the finger, and it gives a little past open.
        XCTAssertEqual(LiveTouchSidebarSpring.dragged(from: 0, by: 153.5, over: 307), 0.5, accuracy: 0.001)
        XCTAssertEqual(LiveTouchSidebarSpring.dragged(from: 1, by: 307, over: 307), 1.12, accuracy: 0.001)
        XCTAssertEqual(LiveTouchSidebarSpring.dragged(from: 0, by: -50, over: 307), 0)
    }

    func testClosedTheSidebarTakesOnlyTouchesAtTheEdgeAndOpenAllOfThem() async throws {
        // The sidebar is the app's own, and opening it reads every saved
        // playlist's categories.
        try stopIfAPlaylistIsSaved()
        let stage = LiveTouchSidebarStage.shared
        let controller = LiveTouchSidebarController(page: .init(leading: 0, guideTop: 300, rowsTop: 350, isWide: false))
        _ = try await window(CGSize(width: 402, height: 874), root: controller)
        addTeardownBlock { @MainActor in stage.controller = nil }
        let view = try XCTUnwrap(controller.view)
        let metrics = try XCTUnwrap(controller.metrics)
        // Closed: the strip beside the guide, and nothing else.
        XCTAssertTrue(view.point(inside: CGPoint(x: 9, y: 600), with: nil))
        XCTAssertFalse(view.point(inside: CGPoint(x: 9, y: 200), with: nil), "Above the guide the edge belongs to the page")
        XCTAssertFalse(view.point(inside: CGPoint(x: 30, y: 700), with: nil))
        // The handle is wider to a finger than the strip, where it stands.
        XCTAssertTrue(view.point(inside: CGPoint(x: 30, y: metrics.grabber.midY), with: nil))
        XCTAssertFalse(view.point(inside: CGPoint(x: 34, y: metrics.grabber.midY), with: nil))
        XCTAssertFalse(view.point(inside: CGPoint(x: 200, y: 600), with: nil))
        XCTAssertNil(view.hitTest(CGPoint(x: 200, y: 600), with: nil))

        controller.settle(open: true)
        XCTAssertTrue(stage.isOpen)
        try await wait("the panel to open") { controller.spring.p == 1 }
        XCTAssertTrue(view.point(inside: CGPoint(x: 380, y: 200), with: nil), "A touch beside the open panel closes it")
        XCTAssertEqual(metrics.panel.width, 312)

        controller.settle(open: false, velocity: -2)
        XCTAssertFalse(stage.isOpen)
        try await wait("the panel to close") { controller.spring.p == 0 }
        XCTAssertFalse(view.point(inside: CGPoint(x: 200, y: 600), with: nil))
    }

    // MARK: A playlist's rows on iPhone

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func broadcasts(_ count: Int) -> [LiveBroadcast] {
        (0..<count).map { LiveBroadcast(playlistID: "p", streamID: $0, name: "Channel \($0)", groupID: nil, logoURL: nil) }
    }

    /// A guide's surroundings with nothing left to the app's own stores,
    /// where a playlist saved on the device would be: no rows are told to
    /// anything, and a channel is one nothing has been heard of. Each test
    /// fills in what it's about.
    private func standIn() -> LiveTouchPhoneGuideView.Source {
        LiveTouchPhoneGuideView.forgetGuides()
        var source = LiveTouchPhoneGuideView.Source()
        source.clock = { [now] in now }
        source.scope = { "test" }
        source.list = { _ in .empty }
        source.read = { _, _, _ in ([], "", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in false }
        source.event = { _ in nil }
        source.isReading = { false }
        return source
    }

    private func programme(_ id: String, _ from: Int, _ to: Int, _ title: String, isFiller: Bool = false) -> LiveProgramme {
        LiveProgramme(channelID: id, start: now.addingTimeInterval(Double(from) * 60), end: now.addingTimeInterval(Double(to) * 60),
                      title: LiveTitle(id: id + title, kind: .movie, title: title), episode: nil, isFiller: isFiller)
    }

    func testOnlyTheRowsNearTheScreenExistInAListOfFiftyThousand() async throws {
        let channels = broadcasts(50_000)
        var shown: [([String], Bool)] = []
        var reads = 0
        var source = standIn()
        source.clock = { [now] in now }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in
            reads += 1
            return ([programme(item.id, -10, 50, "On Now"), programme(item.id, 50, 110, "Later")], "No Guide", 1)
        }
        source.showing = { shown.append(($0, $1)) }
        source.revision = { _ in 1 }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        let page = LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: false)
        let metrics = LiveTouchPhoneMetrics(page: page)
        XCTAssertEqual(metrics.rowHeight, 78)
        guide.apply(LiveTouchPhoneGuideInput(section: .playlist(id: "p"), listKey: "1", playing: nil, metrics: metrics, bottomRoom: 104, isActive: true))
        guide.layoutIfNeeded()
        // A screen of rows, and a screen either side.
        let screen = Int((560 / metrics.rowHeight).rounded(.up))
        XCTAssertLessThanOrEqual(guide.load.rows, screen * 3 + 2)
        XCTAssertGreaterThanOrEqual(guide.load.rows, screen)
        XCTAssertLessThanOrEqual(reads, screen * 3 + 2)
        // Only what's on screen is told to the guide's data.
        let told = try XCTUnwrap(shown.last)
        XCTAssertFalse(told.1)
        XCTAssertLessThanOrEqual(told.0.count, screen + 1)
        XCTAssertEqual(told.0.first, channels[0].id)

        // Deep in the list it's the same few rows, used again.
        let scroller = guide.channelScroller
        XCTAssertEqual(scroller.contentSize.height, CGFloat(50_000) * metrics.rowHeight + 104)
        scroller.contentOffset = CGPoint(x: 0, y: 30_000 * metrics.rowHeight)
        guide.scrollViewDidScroll(scroller)
        guide.scrollViewDidEndDecelerating(scroller)
        XCTAssertLessThanOrEqual(guide.load.rows + guide.load.spare, screen * 6 + 4)
        XCTAssertNotNil(guide.rows[30_000])
        XCTAssertNil(guide.rows[0])
        XCTAssertEqual(guide.rows[30_001]?.item.id, channels[30_001].id)
        XCTAssertEqual(shown.last?.0.first, channels[30_000].id)
    }

    /// VoiceOver scrolls the list with no drag and no fling, so nothing says
    /// when it has stopped. The rows it shows are told to the guide's data
    /// all the same, which is what asks for their guide and their logos.
    func testRowsShownByAScrollNoFingerMadeAreToldToTheGuide() async throws {
        let channels = broadcasts(400)
        var shown: [([String], Bool)] = []
        var source = standIn()
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in ([programme(item.id, -10, 50, "On Now")], "", 1) }
        source.showing = { shown.append(($0, $1)) }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        XCTAssertEqual(shown.last?.0.first, channels[0].id)
        // As VoiceOver's own scroll does it: the offset moves, and that's all.
        guide.channelScroller.contentOffset = CGPoint(x: 0, y: 200 * 78)
        XCTAssertNotNil(guide.rows[200])
        try await wait("the rows on screen to be told") { shown.last?.0.first == channels[200].id && shown.last?.1 == false }
    }

    // MARK: The guide's place

    func testTheGuidesPlaceIsKeptForTheSameSectionOnly() {
        let place = LiveTouchGuidePlace()
        place.remember(.playlist(id: "p"), offset: 62 * 200.5, rowHeight: 62)
        XCTAssertEqual(place.row, 200)
        // The next layout's rows are another height, and it opens at the
        // same row.
        XCTAssertEqual(try XCTUnwrap(place.rows(in: .playlist(id: "p"))), 200.5, accuracy: 0.001)
        XCTAssertNil(place.rows(in: .favourites))
        place.reset(to: .favourites)
        XCTAssertEqual(place.rows(in: .favourites), 0)
        XCTAssertNil(place.rows(in: .playlist(id: "p")))
    }

    /// By its ID, so it's found where it is once the list has been read again.
    func testAChannelChosenInSearchIsBroughtToTheTop() {
        let place = LiveTouchGuidePlace(), channels = (1...30).map { LiveBroadcast(playlistID: "p", streamID: $0, name: "\($0)") }
        place.bring(channels[20].id, in: .playlist(id: "p"))
        XCTAssertNil(place.takeWanted(in: .favourites))
        let wanted = place.takeWanted(in: .playlist(id: "p"))
        XCTAssertEqual(wanted, channels[20].id)
        XCTAssertNil(place.takeWanted(in: .playlist(id: "p")), "Once")
        XCTAssertEqual(LiveTouchGuidePlace.rows(to: channels[20].id, in: LivePlaylistGuideList(broadcasts: channels)), 19, "With the one before over it")
        XCTAssertEqual(LiveTouchGuidePlace.rows(to: channels[20].id, in: LivePlaylistGuideList(broadcasts: Array(channels.dropFirst(10)))), 9)
        XCTAssertNil(LiveTouchGuidePlace.rows(to: "gone", in: LivePlaylistGuideList(broadcasts: channels)))
    }

    private func phoneGuide(_ channels: @escaping () -> [LiveBroadcast], place: LiveTouchGuidePlace) async throws -> LiveTouchPhoneGuideView {
        var source = standIn()
        source.clock = { [now] in now }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels()) }
        source.read = { [self] item, _, _ in ([programme(item.id, -10, 50, "On Now")], "No Guide", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isReading = { false }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), place: place, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        return guide
    }

    private func phoneInput(_ key: String, section: LiveSection = .playlist(id: "p")) -> LiveTouchPhoneGuideInput {
        let page = LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: false)
        return LiveTouchPhoneGuideInput(section: section, listKey: key, playing: nil, metrics: LiveTouchPhoneMetrics(page: page),
                                        bottomRoom: 104, isActive: true)
    }

    @MainActor
    private final class Saved {
        var data: Data?
        var passwords: [String: String] = [:]
    }

    /// A store of the test's own with one playlist of `count` channels, over
    /// a stand-in for the service. Its guide is never fetched from anywhere.
    private func storeWithAPlaylist(of count: Int) async throws -> (store: LivePlaylistStore, section: LiveSection) {
        let service = StandInXtream()
        service.channels = (1...count).map { ["stream_id": $0, "name": "Channel \($0)", "category_id": "2"] }
        let saved = Saved()
        let store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server-a", profile: "one") }, client: service.client, disk: LivePlaylistDiskCache(folder: nil),
            load: { _ in saved.data }, save: { data, _ in saved.data = data }, password: { saved.passwords[$0] },
            savePassword: { password, id in
                saved.passwords[id] = password
                return true
            },
            removePassword: { saved.passwords[$0] = nil },
            guides: XMLTVDownloader(open: { _ in throw URLError(.cannotConnectToHost) }), guidePatience: .milliseconds(30)
        ))
        let playlist = try await store.add(LivePlaylistForm(address: "http://tv.example:8080", username: "harbour", password: "tide-4417"))
        let section = LiveSection.playlist(id: playlist.id)
        store.choose(section)
        try await wait("the playlist's channels") { store.broadcasts(in: section).count == count }
        return (store, section)
    }

    func testARefreshDoesNotMoveTheGuideOrLoseTheRow() async throws {
        var channels = broadcasts(2_000)
        let place = LiveTouchGuidePlace()
        let guide = try await phoneGuide({ channels }, place: place)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        let height: CGFloat = 78
        let scroller = guide.channelScroller
        scroller.contentOffset = CGPoint(x: 0, y: 700 * height + 20)
        guide.scrollViewDidScroll(scroller)
        guide.scrollViewDidEndDecelerating(scroller)
        let row = try XCTUnwrap(guide.rows[700])
        let onScreen = row.frame.minY - scroller.contentOffset.y

        // Read again with nothing changed: the same row views, where they were.
        guide.apply(phoneInput("2"))
        XCTAssertTrue(guide.rows[700] === row)
        XCTAssertEqual(scroller.contentOffset.y, 700 * height + 20)

        // Read again with five channels new at the top of the playlist: the
        // channel that was at the top of the screen still is.
        channels.insert(contentsOf: (9000..<9005).map { LiveBroadcast(playlistID: "p", streamID: $0, name: "New \($0)", groupID: nil, logoURL: nil) }, at: 0)
        guide.apply(phoneInput("3"))
        XCTAssertEqual(scroller.contentOffset.y, 705 * height + 20)
        let moved = try XCTUnwrap(guide.rows[705])
        XCTAssertEqual(moved.item.id, "broadcast.p.700")
        XCTAssertEqual(moved.frame.minY - scroller.contentOffset.y, onScreen)
    }

    /// Unfolding iPhone Duo swaps the phone's guide for the wide one, and
    /// folding it swaps them back. Their rows are different heights, and each
    /// opens with the same channel at its top, as far scrolled past.
    func testAFoldOpensTheNextLayoutsGuideAtTheSameRow() async throws {
        let (store, section) = try await storeWithAPlaylist(of: 600)
        let channels = store.broadcasts(in: section)
        let place = LiveTouchGuidePlace()
        let input = phoneInput("1", section: section)
        let closed = try await phoneGuide({ channels }, place: place)
        closed.apply(input)
        closed.layoutIfNeeded()
        closed.channelScroller.contentOffset = CGPoint(x: 0, y: 300 * 78 + 31)
        closed.scrollViewDidScroll(closed.channelScroller)
        closed.scrollViewDidEndDecelerating(closed.channelScroller)
        closed.removeFromSuperview()

        // Unfolded. The page shows the section before the guide has a size,
        // as it does on screen.
        let metrics = LiveTouchWideMetrics.playlist(pageWidth: 932)
        let open = LiveTouchWideGuideView(metrics: metrics, place: place, store: store)
        open.show(section, arrival: LiveTouchArrival(), from: LiveNowLineMove.Place(metrics))
        let host = UIViewController()
        host.view.addSubview(open)
        open.frame = CGRect(x: 0, y: 0, width: 932, height: 560)
        _ = try await window(CGSize(width: 932, height: 874), root: host)
        open.layoutIfNeeded()
        let height = open.canvas.guide.rowHeight
        XCTAssertGreaterThan(height, 0)
        XCTAssertEqual(open.feed.list.count, 600)
        XCTAssertEqual(open.scrollView.contentOffset.y, (300 + 31.0 / 78) * height, accuracy: 1)

        // Folded again from somewhere else: the phone's guide opens there.
        open.scrollView.contentOffset = CGPoint(x: 0, y: 120.25 * height)
        open.removeFromSuperview()
        let folded = try await phoneGuide({ channels }, place: place)
        folded.apply(input)
        folded.layoutIfNeeded()
        XCTAssertEqual(folded.channelScroller.contentOffset.y, 120.25 * 78, accuracy: 1)
        XCTAssertNotNil(folded.rows[120])
        XCTAssertNil(folded.rows[0])
    }

    // MARK: Now and next

    func testARowSaysWhatIsOnAtATimeAndWhatFollows() {
        let titles = [programme("c", -30, 30, "On Now"), programme("c", 30, 60, "Next"), programme("c", 60, 120, "After That")]
        let atNow = LiveTouchNowNext(titles, at: now)
        XCTAssertEqual(atNow.on?.title.title, "On Now")
        XCTAssertEqual(atNow.next?.title.title, "Next")
        XCTAssertEqual(atNow.until, now.addingTimeInterval(30 * 60), "It's true until what's on ends")
        XCTAssertEqual(atNow.reach, now.addingTimeInterval(120 * 60))
        // A programme is on from the moment it starts, and what's next moves
        // on with it.
        let later = LiveTouchNowNext(titles, at: now.addingTimeInterval(30 * 60))
        XCTAssertEqual(later.on?.title.title, "Next")
        XCTAssertEqual(later.next?.title.title, "After That")
        // The last programme has nothing after it.
        let last = LiveTouchNowNext(titles, at: now.addingTimeInterval(90 * 60))
        XCTAssertEqual(last.on?.title.title, "After That")
        XCTAssertNil(last.next)
    }

    func testAGapSaysOnlyWhatIsNextAndNoGuideSaysNothing() {
        // The blocks a playlist fills its gaps with are time nothing is known
        // about: nothing is on, and what's next is the next real programme.
        let gapped = [programme("c", -30, 20, "Filler", isFiller: true), programme("c", 20, 50, "Later"),
                      programme("c", 50, 110, "Filler", isFiller: true)]
        let gap = LiveTouchNowNext(gapped, at: now)
        XCTAssertNil(gap.on)
        XCTAssertEqual(gap.next?.title.title, "Later")
        XCTAssertEqual(gap.until, now.addingTimeInterval(20 * 60), "Until what's next begins")
        // One of Vivid's own channels goes straight on to the next title.
        let short = [programme("c", -30, -2, "Ended early"), programme("c", 5, 50, "Next"), programme("c", 50, 90, "After")]
        let own = LiveTouchNowNext(short, at: now, runsOn: true)
        XCTAssertEqual(own.on?.title.title, "Next")
        XCTAssertEqual(own.next?.title.title, "After")
        let after = LiveTouchNowNext(gapped, at: now.addingTimeInterval(60 * 60))
        XCTAssertNil(after.on)
        XCTAssertNil(after.next)
        // A channel with no guide: nothing, and nothing known of how far it goes.
        let none = LiveTouchNowNext([programme("c", -30, 600, "Filler", isFiller: true)], at: now)
        XCTAssertEqual(none, LiveTouchNowNext([], at: now))
        XCTAssertNil(none.reach)
        XCTAssertEqual(none.until, .distantFuture)
    }

    // MARK: The times

    private var sydney: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Australia/Sydney")!
        return calendar
    }

    private func clock(_ hour: Int, _ minute: Int, day: Int = 15) -> Date {
        sydney.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute))!
    }

    func testTheTimesAreNowThenEachHalfHourForAsFarAsTheGuideGoes() {
        let times = LiveTouchTimes(now: clock(16, 51), reach: clock(19, 10), calendar: sydney)
        XCTAssertEqual(times.slots, [clock(17, 0), clock(17, 30), clock(18, 0), clock(18, 30), clock(19, 0)])
        // On the half hour itself, that one is now.
        XCTAssertEqual(LiveTouchTimes(now: clock(17, 0), reach: clock(18, 10), calendar: sydney).slots, [clock(17, 30), clock(18, 0)])
        // A day at most, however far the guide goes.
        let long = LiveTouchTimes(now: clock(16, 51), reach: clock(16, 0, day: 20), calendar: sydney)
        XCTAssertEqual(long.slots.count, 48)
        XCTAssertEqual(long.slots.last, clock(16, 30, day: 16))
        // With nothing known of a guide there's only now.
        XCTAssertTrue(LiveTouchTimes(now: clock(16, 51), reach: nil, calendar: sydney).slots.isEmpty)
        XCTAssertTrue(LiveTouchTimes(now: clock(16, 51), reach: clock(16, 55), calendar: sydney).slots.isEmpty)
    }

    func testHalfHoursThatHavePassedDropOffAndTheChosenOneGoesBackToNow() {
        let reach = clock(20, 0)
        let before = LiveTouchTimes(now: clock(16, 51), reach: reach, calendar: sydney)
        XCTAssertEqual(before.kept(clock(17, 0)), clock(17, 0))
        XCTAssertNil(before.kept(nil))
        // 5:00 comes: it's gone from the bar, and choosing it means now.
        let after = LiveTouchTimes(now: clock(17, 0), reach: reach, calendar: sydney)
        XCTAssertEqual(after.slots.first, clock(17, 30))
        XCTAssertNil(after.kept(clock(17, 0)))
        XCTAssertEqual(after.kept(clock(18, 0)), clock(18, 0), "A later choice stays")
        XCTAssertNil(after.kept(clock(23, 0)), "A time that isn't offered isn't kept")
    }

    func testTheFirstTimeAfterMidnightSaysItsDayAndNoneSaysAMOrPM() {
        let english = Locale(identifier: "en_AU")
        let times = LiveTouchTimes(now: clock(23, 10), reach: clock(2, 0, day: 16), calendar: sydney)
        XCTAssertEqual(times.slots.count, 5)
        XCTAssertEqual(times.title(of: clock(23, 30), calendar: sydney, locale: english), "11:30")
        let midnight = times.title(of: clock(0, 0, day: 16), calendar: sydney, locale: english)
        XCTAssertTrue(midnight.hasPrefix("Sat"), midnight)
        XCTAssertTrue(midnight.hasSuffix("12:00"), midnight)
        XCTAssertEqual(times.title(of: clock(0, 30, day: 16), calendar: sydney, locale: english), "12:30", "Only the first one after midnight")
        // The 24 hour clock, where that's the device's.
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(times.title(of: clock(23, 30), calendar: sydney, locale: german), "23:30")
        // Earlier in the day nothing needs a day.
        let day = LiveTouchTimes(now: clock(16, 51), reach: clock(18, 10), calendar: sydney)
        XCTAssertEqual(day.title(of: clock(17, 0), calendar: sydney, locale: english), "5:00")
    }

    func testASwipeGoesOneTimeOnOrBackAndKnowsItsEnds() {
        let times = LiveTouchTimes(now: clock(16, 51), reach: clock(18, 10), calendar: sydney)
        XCTAssertEqual(times.slots, [clock(17, 0), clock(17, 30), clock(18, 0)])
        XCTAssertEqual(times.step(from: nil, forward: true), .to(clock(17, 0)))
        XCTAssertEqual(times.step(from: clock(17, 0), forward: true), .to(clock(17, 30)))
        XCTAssertEqual(times.step(from: clock(17, 30), forward: false), .to(clock(17, 0)))
        XCTAssertEqual(times.step(from: clock(17, 0), forward: false), .to(nil), "Back from the first time is now")
        // The ends: back from now is the sidebar, and on from the last only resists.
        XCTAssertEqual(times.step(from: nil, forward: false), .sidebar)
        XCTAssertEqual(times.step(from: clock(18, 0), forward: true), .resist)
        XCTAssertEqual(LiveTouchTimes(now: clock(16, 51), reach: nil, calendar: sydney).step(from: nil, forward: true), .resist)
        // A swipe towards the leading side goes on: left, or right when the
        // page runs right to left.
        XCTAssertTrue(LiveTouchTimes.isForward(travel: -40, isRightToLeft: false))
        XCTAssertFalse(LiveTouchTimes.isForward(travel: 40, isRightToLeft: false))
        XCTAssertTrue(LiveTouchTimes.isForward(travel: 40, isRightToLeft: true))
        XCTAssertFalse(LiveTouchTimes.isForward(travel: -40, isRightToLeft: true))
    }

    // MARK: Choosing a time

    func testChoosingATimeSwapsTheWordsWhereTheyStand() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = broadcasts(200)
        var time = now
        var reads = 0
        var source = standIn()
        source.clock = { time }
        // The half hours are counted in a zone of the test's own, so the
        // slots are the same wherever it runs.
        source.calendar = utc
        source.scope = { "test" }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in
            reads += 1
            // Channel 1 has a gap after what's on, and channel 2 no guide.
            if item.id == "broadcast.p.2" { return ([], "", 1) }
            if item.id == "broadcast.p.1" { return ([programme(item.id, -10, 20, "On Now"), programme(item.id, 90, 150, "Much Later")], "", 1) }
            return ([programme(item.id, -10, 50, "On Now"), programme(item.id, 50, 110, "Later"), programme(item.id, 110, 170, "Last")], "", 1)
        }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let model = LiveTouchPhoneGuideModel()
        let guide = LiveTouchPhoneGuideView(model: model, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()

        // Now: what's on, and what's next with when it starts.
        let row = try XCTUnwrap(guide.rows[0])
        XCTAssertEqual(row.says.title, "On Now")
        XCTAssertEqual(row.says.next, "\(LivePhoneText.time(now.addingTimeInterval(50 * 60)))  Later")
        XCTAssertFalse(row.says.isNameMain)
        // A channel with no guide is its name alone, as the main line.
        let bare = try XCTUnwrap(guide.rows[2])
        XCTAssertNil(bare.says.title)
        XCTAssertNil(bare.says.next)
        XCTAssertTrue(bare.says.isNameMain)
        // The bar offers each half hour the guide has been seen to reach.
        XCTAssertTrue(model.showsBar)
        XCTAssertEqual(model.slots.count, 5)
        XCTAssertNil(model.chosen)

        // An hour on: the same row views, where they were, with new words.
        let scroller = guide.channelScroller
        scroller.contentOffset.y = 78 * 3 + 5
        guide.scrollViewDidScroll(scroller)
        let third = try XCTUnwrap(guide.rows[3])
        let frame = third.frame, offset = scroller.contentOffset.y, before = reads
        let hour = model.slots[1].date
        model.choose(hour)
        XCTAssertEqual(guide.chosen, hour)
        XCTAssertEqual(model.chosen, hour)
        XCTAssertTrue(guide.rows[3] === third)
        XCTAssertEqual(third.frame, frame)
        XCTAssertEqual(scroller.contentOffset.y, offset)
        XCTAssertEqual(third.says.title, "Later")
        XCTAssertEqual(third.says.next, "\(LivePhoneText.time(now.addingTimeInterval(110 * 60)))  Last")
        // Only the rows on screen were looked up, not the two hundred.
        XCTAssertLessThanOrEqual(reads - before, 9)
        // A gap at the chosen time: the name, then only what's next.
        scroller.contentOffset.y = -10
        guide.scrollViewDidScroll(scroller)
        let gap = try XCTUnwrap(guide.rows[1])
        XCTAssertNil(gap.says.title)
        XCTAssertTrue(gap.says.isNameMain)
        XCTAssertEqual(gap.says.next, "\(LivePhoneText.time(now.addingTimeInterval(90 * 60)))  Much Later")
        XCTAssertEqual(row.says.title, "Later", "A row that was off screen has caught up")

        // The chosen time passes: back to now.
        time = hour.addingTimeInterval(60)
        guide.passTime()
        XCTAssertNil(guide.chosen)
        XCTAssertNil(model.chosen)
        XCTAssertFalse(model.slots.contains { $0.date <= time })
        XCTAssertEqual(row.says.title, "Later", "What's on now, an hour later")

        // Another category starts at now.
        model.choose(model.slots.first?.date)
        XCTAssertNotNil(guide.chosen)
        var other = phoneInput("1")
        other.section = .playlist(id: "q")
        guide.apply(other)
        XCTAssertNil(guide.chosen)
    }

    /// The only channel with a guide is hidden on another device once its row
    /// has been scrolled past: its times go with it.
    func testTheTimeBarForgetsAHiddenChannelThatWasScrolledPast() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        var channels = broadcasts(200)
        let first = channels[0].id
        var source = standIn()
        source.clock = { [now] in now }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in (item.id == first ? [programme(item.id, -10, 170, "On Now")] : [], "", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let model = LiveTouchPhoneGuideModel()
        let guide = LiveTouchPhoneGuideView(model: model, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        XCTAssertFalse(model.slots.isEmpty)
        guide.channelScroller.contentOffset.y = 78 * 60
        guide.scrollViewDidScroll(guide.channelScroller)
        XCTAssertFalse(guide.rows.values.contains { $0.item.id == first })
        // Another one that's hidden takes nothing with it.
        channels.remove(at: 100)
        guide.apply(phoneInput("2"))
        XCTAssertFalse(model.slots.isEmpty)
        channels.removeFirst()
        guide.apply(phoneInput("3"))
        XCTAssertTrue(model.slots.isEmpty)
        LiveTouchPhoneGuideView.forgetGuides()
    }

    /// The time bar ends where the furthest guide does, as channels are hidden
    /// and as what's on them goes.
    func testTheTimeBarEndsWithTheFurthestGuideThatsLeft() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        var channels = broadcasts(200), ends = ["broadcast.p.0": 400, "broadcast.p.1": 100], revision = 1
        var source = standIn()
        source.clock = { [now] in now }
        source.calendar = utc
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in (ends[item.id].map { [programme(item.id, -10, $0, "On Now")] } ?? [], "", revision) }
        source.showing = { _, _ in }
        source.revision = { _ in revision }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let model = LiveTouchPhoneGuideModel()
        let guide = LiveTouchPhoneGuideView(model: model, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        let whole = model.slots.count
        XCTAssertGreaterThan(whole, 5)
        model.choose(model.slots.last?.date)
        XCTAssertNotNil(guide.chosen)
        channels.removeFirst()
        guide.apply(phoneInput("2"))
        XCTAssertLessThan(model.slots.count, 5)
        XCTAssertFalse(model.slots.isEmpty)
        XCTAssertNil(guide.chosen, "That time isn't offered any more")
        // The other's ends sooner than it did.
        let before = model.slots.count
        ends["broadcast.p.1"] = 50
        revision += 1
        guide.passTime()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertLessThan(model.slots.count, before)
        XCTAssertFalse(model.slots.isEmpty)
        // And is over, with the channel still there.
        ends = [:]
        revision += 1
        guide.passTime()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(model.slots.isEmpty)
        LiveTouchPhoneGuideView.forgetGuides()
    }

    func testASectionWithNoGuideHasNoTimeBar() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = broadcasts(20)
        var source = standIn()
        source.clock = { [now] in now }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { _, _, _ in ([], "", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let model = LiveTouchPhoneGuideModel()
        let guide = LiveTouchPhoneGuideView(model: model, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        XCTAssertFalse(model.showsBar)
        XCTAssertTrue(model.slots.isEmpty)
        XCTAssertFalse(guide.step(forward: true), "There's no later time to swipe to")
        LiveTouchPhoneGuideView.forgetGuides()
    }

    /// A channel named for an event says the event and when it is, or that
    /// there's none, and goes by its own short name.
    func testAChannelNamedForAnEventSaysItInItsRow() throws {
        let page = LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: false)
        let metrics = LiveTouchPhoneMetrics(page: page)
        let fonts = LiveTouchPhoneFonts(metrics)
        let row = LiveTouchPhoneRow(metrics: metrics, fonts: fonts)
        row.frame = CGRect(x: 0, y: 0, width: 402, height: metrics.rowHeight)
        func says(_ name: String, at clock: Date, chosen: Date? = nil) throws -> (name: String?, title: String?, next: String?, isNameMain: Bool) {
            let event = try XCTUnwrap(LiveEventReader(now: clock).read(name))
            row.configure(LivePlaylistGuideItem(id: "c", name: name), index: 0, metrics: metrics, fonts: fonts, isEditing: false)
            row.show(.nothing, message: "", isWaiting: false, chosen: nil, event: .init(event, at: chosen ?? clock, now: clock), animated: false)
            return row.says
        }
        let name = "Harbour AU 12: Cricket Mariners v Tides @ Dec 31 6:00PM AEST"
        // 6 pm in Brisbane, and 48 minutes before it.
        let start = Date(timeIntervalSince1970: 1_798_704_000), before = start.addingTimeInterval(-48 * 60)
        let event = try XCTUnwrap(LiveEventReader(now: start).read(name))
        XCTAssertEqual(event.start, start)
        let coming = try says(name, at: before)
        XCTAssertEqual(coming.name, "Harbour AU 12")
        XCTAssertEqual(coming.title, "Cricket Mariners v Tides")
        XCTAssertEqual(coming.next, LiveEventText.line(event, at: before))
        XCTAssertTrue(coming.next?.contains("48") == true)
        XCTAssertFalse(coming.isNameMain)
        XCTAssertFalse(row.isMarkedLive)
        // On: marked, with when it started.
        let live = try says(name, at: start.addingTimeInterval(60))
        XCTAssertEqual(live.title, "Cricket Mariners v Tides")
        XCTAssertEqual(live.next, LiveEventText.line(event, at: start.addingTimeInterval(60)))
        XCTAssertNotEqual(live.next, coming.next)
        XCTAssertTrue(row.isMarkedLive)
        XCTAssertEqual(row.accessibilityLabel, "Harbour AU 12")
        XCTAssertEqual(row.accessibilityValue, [LiveEventText.live, "Cricket Mariners v Tides", live.next].compactMap { $0 }.joined(separator: ", "))
        // At a later time it isn't said to be live then, and it's dim once
        // that's after it.
        _ = try says(name, at: start.addingTimeInterval(60), chosen: start.addingTimeInterval(3600))
        XCTAssertFalse(row.isMarkedLive)
        XCTAssertEqual(row.event?.isOver, false)
        _ = try says(name, at: start.addingTimeInterval(60), chosen: start.addingTimeInterval(5 * 3600))
        XCTAssertEqual(row.event?.isOver, true)
        // Over: its name stays, and says so.
        let over = try says(name, at: start.addingTimeInterval(5 * 3600))
        XCTAssertEqual(over.title, "Cricket Mariners v Tides")
        XCTAssertEqual(over.next, LiveEventText.ended)
        XCTAssertFalse(over.isNameMain)
        // A time that can't be placed is as it was written.
        let written = try says("Harbour AU 12: Cricket Mariners v Tides @ Dec 31 6:00PM", at: before)
        XCTAssertEqual(written.next, "Dec 31 6:00PM")
        // With no time in the name: two lines.
        let timeless = try says("Harbour AU 04: Darts Harbour World Championship Day 17", at: now)
        XCTAssertEqual(timeless.title, "Darts Harbour World Championship Day 17")
        XCTAssertNil(timeless.next)
        XCTAssertEqual(row.wordsFrame.midY, metrics.rowHeight / 2, accuracy: 1.5)
        // No event.
        let none = try says("Harbour AU 50: NO EVENT", at: now)
        XCTAssertEqual(none.name, "Harbour AU 50")
        XCTAssertTrue(none.isNameMain)
        XCTAssertNil(none.title)
        XCTAssertEqual(none.next, LiveEventText.none)
        XCTAssertEqual(row.accessibilityValue, LiveEventText.none)
        // Any other channel is as it was: its whole name, and what's on.
        row.configure(LivePlaylistGuideItem(id: "c", name: "AU: Bein Sports 1"), index: 0, metrics: metrics, fonts: fonts, isEditing: false)
        row.show(LiveTouchNowNext([programme("c", -10, 50, "On Now")], at: now), message: "", isWaiting: false, chosen: nil, animated: false)
        XCTAssertEqual(row.says.name, "AU: Bein Sports 1")
        XCTAssertEqual(row.says.title, "On Now")
        XCTAssertNil(row.says.next)
    }

    /// A section of only event channels with no time in their names has no
    /// time bar, and its rows say the same at every time.
    func testEventChannelsCountAsHavingNoGuide() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = (0..<6).map { LiveBroadcast(playlistID: "p", streamID: $0, name: "Harbour AU 0\($0): Match \($0)", groupID: nil, logoURL: nil) }
        var source = standIn()
        source.clock = { [now] in now }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        // A filler guide, as event channels often have.
        source.read = { [self] item, _, _ in ([programme(item.id, -60, 600, "Filler", isFiller: true)], "", 1) }
        source.event = { [now] item in LiveEventReader(now: now).read(item.name) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let model = LiveTouchPhoneGuideModel()
        let guide = LiveTouchPhoneGuideView(model: model, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        XCTAssertFalse(model.showsBar)
        XCTAssertTrue(model.slots.isEmpty)
        XCTAssertEqual(guide.rows[2]?.says.name, "Harbour AU 02")
        XCTAssertEqual(guide.rows[2]?.says.title, "Match 2")
        LiveTouchPhoneGuideView.forgetGuides()
    }

    // MARK: Review fixes

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// A list shorter than the room under it, pulled past its end: the first
    /// row "on screen" is then past the last there is, which once made a
    /// range that ran backwards and stopped the app.
    func testScrollingPastTheEndOfAShortListIsSafe() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = broadcasts(2)
        var source = standIn()
        source.clock = { [now] in now }
        source.scope = { "test" }
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in ([programme(item.id, -10, 50, "On Now")], "", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        // Hardly taller than the time bar, as in a small window.
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 160)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        var input = phoneInput("1")
        input.bottomRoom = 400
        guide.apply(input)
        guide.layoutIfNeeded()
        let scroller = guide.channelScroller
        XCTAssertEqual(scroller.contentSize.height, 2 * 78 + 400)
        // Well into the room under the last row, and on past the end.
        for y in [300, 400, 556, 2_000] as [CGFloat] {
            scroller.contentOffset.y = y
            guide.scrollViewDidScroll(scroller)
            guide.scrollViewDidEndDecelerating(scroller)
            XCTAssertTrue(guide.rows.keys.allSatisfy { (0..<2).contains($0) }, "\(y)")
        }
        // And back to the rows there are.
        scroller.contentOffset.y = 0
        guide.scrollViewDidScroll(scroller)
        XCTAssertNotNil(guide.rows[0])
    }

    /// A guide that's corrected keeps a title's place and time and changes
    /// its words, which the row has to draw again.
    func testACorrectedTitleIsDrawnAgain() {
        let page = LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: false)
        let metrics = LiveTouchPhoneMetrics(page: page)
        let fonts = LiveTouchPhoneFonts(metrics)
        let row = LiveTouchPhoneRow(metrics: metrics, fonts: fonts)
        row.frame = CGRect(x: 0, y: 0, width: 402, height: metrics.rowHeight)
        row.configure(LivePlaylistGuideItem(id: "c", name: "Channel"), index: 0, metrics: metrics, fonts: fonts, isEditing: false)
        let wrong = [programme("c", -10, 50, "Wrong Title"), programme("c", 50, 110, "Wrong Next")]
        row.show(LiveTouchNowNext(wrong, at: now), message: "", isWaiting: false, chosen: nil, animated: false)
        XCTAssertEqual(row.says.title, "Wrong Title")
        // The same places in the timetable, with other words.
        let right = [programme("c", -10, 50, "Right Title"), programme("c", 50, 110, "Right Next")]
        XCTAssertEqual(right[0].id, wrong[0].id)
        row.show(LiveTouchNowNext(right, at: now), message: "", isWaiting: false, chosen: nil, animated: false)
        XCTAssertEqual(row.says.title, "Right Title")
        XCTAssertEqual(row.says.next, "\(LivePhoneText.time(now.addingTimeInterval(50 * 60)))  Right Next")
        // Tonight's Film keeps its mark once it's what's on, for VoiceOver too.
        var film = programme("c", -10, 50, "Right Title")
        film.isTonightsFilm = true
        row.show(LiveTouchNowNext([film], at: now), message: "", isWaiting: false, chosen: nil, animated: false)
        XCTAssertEqual(row.says.title, "Right Title  \(LivePhoneText.tonightsFilm)")
        XCTAssertEqual(row.accessibilityValue, "Right Title, \(LivePhoneText.tonightsFilm)")
        // And loses it with the next title.
        row.show(LiveTouchNowNext(right, at: now), message: "", isWaiting: false, chosen: nil, animated: false)
        XCTAssertEqual(row.says.title, "Right Title")
    }

    /// A row kept ready beside the screen isn't looked at as time passes, so
    /// it's read again as it comes on: it must never show, or start, a title
    /// that has ended.
    func testARowComingOnScreenSaysWhatIsOnNow() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = broadcasts(60)
        var time = now
        var source = standIn()
        source.clock = { time }
        source.scope = { "test" }
        source.calendar = utc
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in ([programme(item.id, -10, 50, "First"), programme(item.id, 50, 110, "Second")], "", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1"))
        guide.layoutIfNeeded()
        // Row 10 exists, a screen below what's showing.
        let waiting = try XCTUnwrap(guide.rows[10])
        XCTAssertEqual(waiting.says.title, "First")
        // An hour goes by with nothing passing time on for it.
        time = now.addingTimeInterval(60 * 60)
        let scroller = guide.channelScroller
        scroller.contentOffset.y = 78 * 8
        guide.scrollViewDidScroll(scroller)
        XCTAssertTrue(guide.rows[10] === waiting)
        XCTAssertEqual(waiting.says.title, "Second")
    }

    /// What a tap on one of Vivid's own channels plays, in My Channels and
    /// in Favourites alike.
    func testATapOnOneOfVividsOwnChannelsPlaysWhatItsRowSays() {
        let on = programme("c", -10, 50, "On Now")
        let later = programme("c", 50, 110, "Later")
        let over = programme("c", -90, -10, "Over")
        let chosen = now.addingTimeInterval(60 * 60)
        // At Now a tap joins the channel, even if the row still says a
        // title that has ended: it's never started again from its beginning.
        XCTAssertEqual(LiveTouchPhoneGuideView.ownTap(on: on, chosen: nil, now: now), .channel)
        XCTAssertEqual(LiveTouchPhoneGuideView.ownTap(on: over, chosen: nil, now: now), .channel)
        // With a later time chosen: the title on then plays from its
        // beginning, unless it's the one that's on now.
        XCTAssertEqual(LiveTouchPhoneGuideView.ownTap(on: later, chosen: chosen, now: now), .fromBeginning(later))
        XCTAssertEqual(LiveTouchPhoneGuideView.ownTap(on: on, chosen: chosen, now: now), .channel)
        XCTAssertEqual(LiveTouchPhoneGuideView.ownTap(on: over, chosen: chosen, now: now), .nothing)
        XCTAssertEqual(LiveTouchPhoneGuideView.ownTap(on: nil, chosen: nil, now: now), .nothing)
    }

    /// A category has a time bar or not by itself: one with no guide doesn't
    /// take the bar of another in the same playlist.
    func testEachCategoryKnowsItsOwnGuide() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = broadcasts(6)
        var hasGuide = true
        var source = standIn()
        source.clock = { [now] in now }
        source.scope = { "test" }
        source.calendar = utc
        source.list = { _ in LivePlaylistGuideList(broadcasts: channels) }
        source.read = { [self] item, _, _ in hasGuide ? ([programme(item.id, -10, 50, "On Now"), programme(item.id, 50, 170, "Later")], "", 1) : ([], "", 1) }
        source.showing = { _, _ in }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let model = LiveTouchPhoneGuideModel()
        let guide = LiveTouchPhoneGuideView(model: model, source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        var input = phoneInput("1")
        input.section = .group(playlistID: "p", groupID: "sport")
        guide.apply(input)
        guide.layoutIfNeeded()
        XCTAssertTrue(model.showsBar)
        XCTAssertFalse(model.slots.isEmpty)
        // Another category of the same playlist, with no guide.
        hasGuide = false
        input.section = .group(playlistID: "p", groupID: "events")
        guide.apply(input)
        guide.layoutIfNeeded()
        XCTAssertFalse(model.showsBar)
        XCTAssertTrue(model.slots.isEmpty)
        // And back: the first one still has its own.
        hasGuide = true
        input.section = .group(playlistID: "p", groupID: "sport")
        guide.apply(input)
        guide.layoutIfNeeded()
        XCTAssertTrue(model.showsBar)
        LiveTouchPhoneGuideView.forgetGuides()
    }

    /// Going back to Vivid's own channels tells the playlists' guide its rows
    /// have left the screen, so it stops asking the service about them.
    func testGoingBackToMyChannelsStopsAskingAboutThePlaylistsRows() async throws {
        LiveTouchPhoneGuideView.forgetGuides()
        let channels = broadcasts(6)
        var told: [([String], Bool)] = []
        var source = standIn()
        source.clock = { [now] in now }
        source.scope = { "test" }
        source.list = { section in
            section == .library
                ? LivePlaylistGuideList(items: [LivePlaylistGuideItem(id: "studio.a", name: "Own", kind: .own)])
                : LivePlaylistGuideList(broadcasts: channels)
        }
        source.read = { [self] item, _, _ in ([programme(item.id, -10, 50, "On Now")], "", 1) }
        source.showing = { told.append(($0, $1)) }
        source.revision = { _ in 1 }
        source.isKnown = { _ in true }
        source.isReading = { false }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        var input = phoneInput("1")
        guide.apply(input)
        guide.layoutIfNeeded()
        XCTAssertEqual(told.last?.0.first, channels[0].id)
        // The same guide lists Vivid's own channels, as it does while a
        // playlist's channel plays on in the preview.
        input.section = .library
        guide.apply(input)
        guide.layoutIfNeeded()
        XCTAssertEqual(told.last?.0, [])
        XCTAssertEqual(told.last?.1, false)
        // Nothing of Vivid's own is ever told to it.
        let count = told.count
        guide.scrollViewDidEndDecelerating(guide.channelScroller)
        XCTAssertEqual(told.count, count)
        LiveTouchPhoneGuideView.forgetGuides()
    }

    /// What the row of one of Vivid's own channels is read from, standing in
    /// for the app's timetables and player. It changes without the channel's
    /// revision moving.
    @MainActor
    @Observable
    fileprivate final class OwnListing {
        var programmes: [LiveProgramme] = []
        var words = ""
    }

    /// One of Vivid's own channels in Favourites, whose list's key says
    /// nothing of what's on it. Start Over, a title started from later on and
    /// a timetable that can't be read all leave the channel's revision where
    /// it was, and its row follows each of them all the same.
    func testOneOfVividsOwnInFavouritesFollowsWhatPlaysAndWhatItHasLoaded() async throws {
        let listing = OwnListing()
        let listed = programme("studio.a", -10, 50, "Listed")
        listing.programmes = [listed, programme("studio.a", 50, 110, "After")]
        var source = standIn()
        source.list = { _ in LivePlaylistGuideList(items: [LivePlaylistGuideItem(id: "studio.a", name: "Own", kind: .own)]) }
        source.read = { _, _, _ in (listing.programmes, listing.words, 1) }
        source.isKnown = { _ in true }
        let guide = LiveTouchPhoneGuideView(model: LiveTouchPhoneGuideModel(), source: source)
        let host = UIViewController()
        host.view.addSubview(guide)
        guide.frame = CGRect(x: 0, y: 0, width: 402, height: 560)
        _ = try await window(CGSize(width: 402, height: 874), root: host)
        guide.apply(phoneInput("1", section: .favourites))
        guide.layoutIfNeeded()
        let row = try XCTUnwrap(guide.rows[0])
        XCTAssertEqual(row.content.on, listed)

        // Start Over: the same title, at the times it's really on.
        let restarted = listed.airing(from: now.addingTimeInterval(-60), to: now.addingTimeInterval(59 * 60))
        listing.programmes = [restarted, programme("studio.a", 59, 119, "After")]
        try await wait("the row to follow Start Over") { row.content.on == restarted }
        XCTAssertEqual(row.content.next?.start, now.addingTimeInterval(59 * 60))

        // A title started from later on plays in its place.
        let picked = programme("studio.a", -5, 90, "Picked")
        listing.programmes = [picked]
        try await wait("the row to say what plays") { row.content.on == picked }

        // And then its timetable can't be read.
        listing.programmes = []
        listing.words = "Couldn't Load"
        try await wait("the row to say why it has nothing") { row.content.on == nil && row.accessibilityValue == "Couldn't Load" }
        XCTAssertTrue(guide.rows[0] === row)
    }

    /// Sync can bring a favourite's name and logo after the channel itself,
    /// with nothing else about the list changing.
    func testAFavouritesNameOrLogoChangesItsListsKey() {
        func key(_ name: String, _ logo: String?) -> String {
            LiveTouchPhoneGuide.favouritesKey([
                .broadcast(LiveBroadcast(playlistID: "p", streamID: 1, name: name, groupID: nil, logoURL: logo)),
                .broadcast(LiveBroadcast(playlistID: "p", streamID: 2, name: "Other", groupID: nil, logoURL: nil))
            ])
        }
        XCTAssertEqual(key("One", nil), key("One", nil))
        XCTAssertNotEqual(key("One", nil), key("One HD", nil))
        XCTAssertNotEqual(key("One", nil), key("One", "http://logos.example/one.png"))
        let days: [Int?] = [nil, 0, 7]
        XCTAssertEqual(Set(days.map { LiveTouchPhoneGuide.favouritesKey([.broadcast(LiveBroadcast(playlistID: "p", streamID: 1, name: "One", catchUpDays: $0))]) }).count, 3)
    }

    /// A favourite that's picked up is moved only while it's still where
    /// the drag left it. If the order came in from another device meanwhile,
    /// the lift ends, and neither it nor its neighbour is moved.
    func testAPickedUpFavouriteIsOnlyMovedFromWhereItWasLeft() {
        let order = ["a", "b", "c"]
        XCTAssertTrue(LiveTouchChannels.isHeld("b", at: 1, in: order))
        // "a" was removed elsewhere: "c" is now where "b" was held.
        XCTAssertFalse(LiveTouchChannels.isHeld("b", at: 1, in: ["b", "c"]))
        // Reordered elsewhere.
        XCTAssertFalse(LiveTouchChannels.isHeld("b", at: 1, in: ["b", "a", "c"]))
        // Gone, or past the end.
        XCTAssertFalse(LiveTouchChannels.isHeld("b", at: 1, in: ["a"]))
        XCTAssertFalse(LiveTouchChannels.isHeld("b", at: 1, in: []))
    }

    /// In the hour a clock goes back through twice, the next half hour is
    /// counted from the moment itself and is never one that's past.
    func testTheHalfHoursAreAheadWhenTheClocksGoBack() throws {
        // Sydney, 4 April 2027: 3:00 am daylight time becomes 2:00 am again.
        let second = try Date("2027-04-03T16:10:00Z", strategy: .iso8601)
        XCTAssertEqual(sydney.component(.hour, from: second), 2)
        XCTAssertEqual(sydney.component(.hour, from: second.addingTimeInterval(-3600)), 2, "The same hour, the first time round")
        for moment in [second.addingTimeInterval(-3600), second, second.addingTimeInterval(25 * 60), second.addingTimeInterval(3600)] {
            let times = LiveTouchTimes(now: moment, reach: moment.addingTimeInterval(3 * 3600), calendar: sydney)
            XCTAssertEqual(times.slots.count, 6, "\(moment)")
            XCTAssertTrue(times.slots.allSatisfy { $0 > moment }, "\(moment)")
            XCTAssertLessThanOrEqual(try XCTUnwrap(times.slots.first).timeIntervalSince(moment), 30 * 60, "\(moment)")
            // Every one of them can be chosen, and a swipe from now reaches the first.
            XCTAssertEqual(times.kept(times.slots.first), times.slots.first)
            XCTAssertEqual(times.step(from: nil, forward: true), .to(times.slots.first))
            for slot in times.slots { XCTAssertEqual(sydney.component(.minute, from: slot) % 30, 0) }
        }
        // A zone three quarters of an hour from the next still gets its own half hours.
        var kathmandu = Calendar(identifier: .gregorian)
        kathmandu.timeZone = TimeZone(identifier: "Asia/Kathmandu")!
        let there = LiveTouchTimes(now: second, reach: second.addingTimeInterval(2 * 3600), calendar: kathmandu)
        XCTAssertEqual(kathmandu.component(.minute, from: try XCTUnwrap(there.slots.first)) % 30, 0)
    }

    func testTheRowIsTheApprovedTileAndLinesAndGrowsWithTheText() {
        let page = LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large, isRightToLeft: false)
        let metrics = LiveTouchPhoneMetrics(page: page)
        XCTAssertEqual(metrics.rowHeight, 78)
        XCTAssertEqual(metrics.tileFrame, CGRect(x: 18, y: 8, width: 88, height: 62))
        XCTAssertEqual(metrics.textStart, 120)
        XCTAssertEqual(metrics.playingFrame, CGRect(x: 10, y: 0, width: 382, height: 78))
        // Right to left mirrors it.
        let mirrored = LiveTouchPhoneMetrics(page: LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: .large,
                                                                         isRightToLeft: true))
        XCTAssertEqual(mirrored.place(mirrored.tileFrame).maxX, 402 - 18)
        // Larger text makes every row taller, and its three lines still fit.
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
            let big = LiveTouchPhoneMetrics(page: LivePhoneGuideMetrics(width: 402, leading: 0, timeStart: 190, isShort: false, typeSize: size,
                                                                        isRightToLeft: false))
            let fonts = LiveTouchPhoneFonts(big)
            let row = LiveTouchPhoneRow(metrics: big, fonts: fonts)
            row.frame = CGRect(x: 0, y: 0, width: 402, height: big.rowHeight)
            row.configure(LivePlaylistGuideItem(id: "c", name: "AU: Bein Sports 1"), index: 0, metrics: big, fonts: fonts, isEditing: false)
            let content = LiveTouchNowNext([programme("c", -10, 50, "ATP Review : London"), programme("c", 50, 110, "Halle Highlights")], at: now)
            row.show(content, message: "", isWaiting: false, chosen: nil, animated: false)
            XCTAssertGreaterThanOrEqual(row.wordsFrame.minY, 4, "\(size)")
            XCTAssertLessThanOrEqual(row.wordsFrame.maxY, big.rowHeight - 4, "\(size)")
            XCTAssertEqual(row.wordsFrame.midY, big.rowHeight / 2, accuracy: 1.5, "\(size)")
            XCTAssertGreaterThanOrEqual(big.rowHeight, 78)
        }
    }

    func testAPickedUpRowScrollsTheListNearItsEdges() {
        // Well inside, nothing moves.
        XCTAssertEqual(LiveTouchEdgeScroll.speed(touch: 300, top: 50, bottom: 560), 0)
        // Nearer the edge is faster, up at the top and down at the bottom.
        let nearTop = LiveTouchEdgeScroll.speed(touch: 90, top: 50, bottom: 560)
        let atTop = LiveTouchEdgeScroll.speed(touch: 50, top: 50, bottom: 560)
        XCTAssertLessThan(nearTop, 0)
        XCTAssertLessThan(atTop, nearTop)
        XCTAssertEqual(atTop, -LiveTouchEdgeScroll.fastest)
        XCTAssertEqual(LiveTouchEdgeScroll.speed(touch: 600, top: 50, bottom: 560), LiveTouchEdgeScroll.fastest)
        XCTAssertGreaterThan(LiveTouchEdgeScroll.speed(touch: 520, top: 50, bottom: 560), 0)
    }

    // MARK: The quick refresh

    func testTheQuickRefreshSaysNothingWithNoPlaylist() throws {
        // A store of the test's own, with no playlist and a stand-in for the
        // service, so nothing here can reach a playlist saved on the device.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LiveTouchPlaylistsTests-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let service = StandInXtream()
        let store = LivePlaylistStore(environment: LivePlaylistEnvironment(
            scope: { LiveScope(server: "server-a", profile: "one") }, client: service.client, disk: LivePlaylistDiskCache(folder: folder),
            load: { _ in nil }, save: { _, _ in }, password: { _ in nil }, savePassword: { _, _ in true }, removePassword: { _ in }
        ))
        XCTAssertTrue(store.playlists.isEmpty)
        var said: [String?] = []
        let refresh = LiveQuickRefresh(store: store, say: { words, _ in said.append(words) })
        refresh.start()
        XCTAssertFalse(refresh.isWorking)
        XCTAssertTrue(said.isEmpty)
        XCTAssertTrue(service.requests.isEmpty)
        // The words are the brief's own, in whichever language the test runs.
        XCTAssertEqual(LiveQuickRefresh.workingWords, String(localized: "Refreshing Playlist and EPG"))
        XCTAssertEqual(LiveQuickRefresh.doneWords, String(localized: "Playlist and EPG Updated"))
        XCTAssertNotEqual(LiveQuickRefresh.failedWords(.channels(.wrongLogin)), LiveQuickRefresh.failedWords(.channels(.unreachable)))
    }

    func testWithNoPlaylistVoiceOversActionsAreExactlyAsTheyWere() throws {
        try stopIfAPlaylistIsSaved()
        let channel = LiveChannel(source: .series(id: "one"), sourceName: "Blockbusters", seed: 1, anchor: .now)
        let actions = LiveChannelMenu.sections(for: channel).joined().map { UIAccessibilityCustomAction(name: $0.title) { _ in true } }
        let after = LiveFavouriteMark.adding(to: actions, for: channel)
        XCTAssertEqual(after.count, actions.count)
        XCTAssertTrue(zip(after, actions).allSatisfy { $0 === $1 })
    }
}
#endif
