import SwiftUI
import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Live's page with its real player on a real file: one picture that grows
/// and shrinks without loading, and a channel left playing that leaves
/// nothing behind.
@MainActor
final class LivePlayerHostTests: XCTestCase {
    private static let clipLength = 2.0

    override func setUp() async throws {
        try await super.setUp()
        VividPlaybackHold.shared.resetForTesting()
    }

    override func tearDown() async throws {
        VividPlaybackHold.shared.resetForTesting()
        try await super.tearDown()
    }

    // MARK: Fixtures

    /// A channel of one short clip after another, each two seconds long.
    @MainActor
    private final class Channel {
        let first = Date.now
        let titles: Int
        private(set) var opened: [Double] = []
        private(set) var players = 0
        private(set) var playback: LivePlayback!
        /// The engine core each title had. A core still here once its title
        /// has gone has leaked.
        private(set) var cores: [WeakBox<VividPlayerCore>] = []

        struct WeakBox<Object: AnyObject> { weak var object: Object? }

        init(file: URL, titles: Int) {
            self.titles = titles
            let timetable = LivePlayback.Timetable(
                channels: { ["clips"] },
                current: { [unowned self] _ in self.programme(Int(Date.now.timeIntervalSince(self.first) / clipLength)) },
                after: { [unowned self] in self.programme(Int(($0.start.timeIntervalSince(self.first) / clipLength).rounded()) + 1) },
                couldNotPlay: { XCTFail("\($0.contentID) should have played") }
            )
            playback = LivePlayback(timetable: timetable) { [unowned self] in
                self.players += 1
                let model = PlayerViewModel()
                let recorder = PlayerTestRecorder()
                model.testRecorder = recorder
                model.vividPlaybackController.setMuted(true)
                recorder.prepareFreshPlayback = { [unowned self, unowned model] position in
                    self.opened.append(position ?? 0)
                    if let core = model.vividEngine.surface.core { self.cores.append(WeakBox(object: core)) }
                    return try Self.prepared(file, id: model.lastLoadRequest?.contentId ?? "", at: position ?? 0)
                }
                return model
            }
        }

        private func programme(_ index: Int) -> LiveProgramme? {
            guard index >= 0, index < titles else { return nil }
            let start = first.addingTimeInterval(Double(index) * clipLength)
            return LiveProgramme(channelID: "clips", start: start, end: start.addingTimeInterval(clipLength),
                                 title: LiveTitle(id: "clip\(index)", kind: .movie, title: "Clip \(index)"), episode: nil)
        }

        private static func prepared(_ file: URL, id: String, at position: Double) throws -> PreparedPlayback {
            let detail = try JSONDecoder().decode(WatchDetail.self, from: Data(#"""
                {"contentId":"\#(id)","type":"movie","title":"\#(id)","versions":[{"fileId":1}]}
                """#.utf8))
            let version = FileVersion(
                fileId: 1, fileName: "clip.mp4", resolution: "160x90", codecVideo: "h264", codecAudio: "aac", hdr: false,
                container: "mp4", fileSize: 1_000, duration: clipLength, bitrate: 100_000, videoTracks: nil,
                audioTracks: nil, subtitleTracks: nil, chapters: nil, intro: nil, credits: nil, recap: nil)
            return PreparedPlayback(watchDetail: detail, selectedVersion: version, session: PlaybackSessionResponse(
                sessionId: "live-\(id)", userId: nil, profileId: nil, mediaFileId: 1, playMethod: "DirectPlay",
                position: position, isPaused: false, streamUrl: file.absoluteString, audioTrackIndex: nil,
                durationSeconds: clipLength, subtitleUrls: nil, playbackInfo: nil))
        }
    }

    /// Says where the page really put its slot.
    private final class Marker: UIView {}

    private struct MarkerView: UIViewRepresentable {
        func makeUIView(context: Context) -> Marker { Marker() }
        func updateUIView(_ view: Marker, context: Context) {}
    }

    private struct Page: View {
        let slot: CGRect
        var body: some View {
            Color.black
                .overlay(alignment: .topLeading) {
                    MarkerView()
                        .frame(width: slot.width, height: slot.height)
                        .livePreviewSlot(cornerRadius: 12)
                        .offset(x: slot.minX, y: slot.minY)
                }
                .ignoresSafeArea()
        }
    }

    /// A page as the app has them: inside the safe area, with room kept at
    /// the bottom for the tab bar, and its preview against one of the edges.
    private struct EdgePage: View {
        enum Place: CaseIterable { case top, leading, bottom, inset }
        let place: Place

        var body: some View {
            GeometryReader { proxy in
                let size = proxy.size
                let width = place == .top ? size.width : min(size.width, size.height) * 0.6
                let height = width * 9 / 16
                let x: CGFloat = place == .inset ? 30 : 0
                let y: CGFloat = place == .top ? 0 : place == .bottom ? size.height - height : 40
                MarkerView()
                    .frame(width: width, height: height)
                    .livePreviewSlot(cornerRadius: place == .top ? 0 : 12)
                    .offset(x: x, y: y)
            }
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 50) }
        }
    }

    private let slot = CGRect(x: 40, y: 60, width: 320, height: 180)

    private func show(_ channel: Channel, direction: LayoutDirection = .leftToRight) async throws -> UIWindow {
        try await show(channel, page: Page(slot: slot), direction: direction)
    }

    private func show(_ channel: Channel, page: some View,
                      direction: LayoutDirection = .leftToRight) async throws -> UIWindow {
        let scene = try await TestWindowScene.connected()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: LivePlayerHost(playback: channel.playback) {
            page
        }.environment(AppRouter()).environment(\.layoutDirection, direction))
        window.isHidden = false
        addTeardownBlock { @MainActor in
            channel.playback.stop()
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        return window
    }

    private func file() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "v3_h264_aac", withExtension: "mp4"))
    }

    private func wait(_ what: String, seconds: Double = 20, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), what)
    }

    private func views<Kind: UIView>(of kind: Kind.Type, in view: UIView) -> [Kind] {
        (view as? Kind).map { [$0] } ?? view.subviews.flatMap { views(of: kind, in: $0) }
    }

    private func surfaces(in view: UIView) -> [VividMPVHostView] { views(of: VividMPVHostView.self, in: view) }

    /// Where a view is drawn, transforms included.
    private func shown(_ view: UIView, in window: UIWindow) -> CGRect { view.convert(view.bounds, to: window) }

    // MARK: One picture

    func testThePictureGrowsAndShrinksWithoutLoading() async throws {
        let channel = Channel(file: try file(), titles: 1_000)
        let window = try await show(channel)
        XCTAssertNil(channel.playback.player, "nothing is made until a channel is pressed")
        XCTAssertTrue(surfaces(in: window).isEmpty)

        channel.playback.press(channel: "clips")
        try await wait("a first picture") { channel.playback.hasPicture }
        let player = try XCTUnwrap(channel.playback.player)
        // One long pause, so the clip can't end in the middle of the test.
        player.vividPlaybackController.pause()
        let surface = try XCTUnwrap(surfaces(in: window).first)
        XCTAssertEqual(surfaces(in: window).count, 1)
        XCTAssertTrue(surface === player.vividEngine.surface)
        let core = try XCTUnwrap(player.vividEngine.surface.core)
        let layer = try XCTUnwrap(core.sampleBufferDisplayLayer)
        let loads = channel.opened.count
        let position = player.currentTime
        XCTAssertEqual(shown(surface, in: window).width, slot.width, accuracy: 1)
        XCTAssertEqual(shown(surface, in: window).minX, slot.minX, accuracy: 1)
        XCTAssertEqual(shown(surface, in: window).minY, slot.minY, accuracy: 1)
        let laidOut = surface.bounds.size
        XCTAssertEqual(player.vividEngine.displayMatching, .deferred)

        for _ in 0..<3 {
            channel.playback.expand()
            XCTAssertEqual(channel.playback.phase, .expanding)
            try await wait("full screen") { channel.playback.phase == .fullScreen }
            window.layoutIfNeeded()
            XCTAssertEqual(shown(surface, in: window).width, window.bounds.width, accuracy: 1)
            #if os(tvOS)
            XCTAssertEqual(player.vividEngine.displayMatching, .automatic)
            XCTAssertEqual(surface.bounds.size, laidOut, "Apple TV never lays the video out again")
            #endif
            channel.playback.returnToPreview()
            try await wait("the preview") { channel.playback.phase == .preview }
            window.layoutIfNeeded()
            XCTAssertEqual(shown(surface, in: window).width, slot.width, accuracy: 1)
            XCTAssertEqual(player.vividEngine.displayMatching, .deferred)
        }
        XCTAssertEqual(surfaces(in: window).count, 1)
        XCTAssertTrue(surfaces(in: window).first === surface)
        XCTAssertTrue(player.vividEngine.surface.core === core, "the same engine core")
        XCTAssertTrue(core.sampleBufferDisplayLayer === layer)
        XCTAssertEqual(channel.opened.count, loads, "nothing loaded")
        XCTAssertEqual(player.currentTime, position, accuracy: 0.2, "nothing sought")
        XCTAssertEqual(channel.players, 1)
    }

    /// Every frame of a move, as it's drawn.
    @MainActor
    private final class Frames: NSObject {
        private(set) var all: [CGRect] = []
        private(set) var screens: [CGSize] = []
        private let window: UIWindow
        private let read: () -> CGRect
        private var link: CADisplayLink?

        init(in window: UIWindow, _ read: @escaping () -> CGRect) {
            self.window = window
            self.read = read
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }

        @objc private func tick() {
            all.append(read())
            screens.append(window.bounds.size)
        }

        func stop() -> [CGRect] {
            link?.invalidate()
            link = nil
            return all
        }
    }

    private func assertSame(_ one: CGRect, _ other: CGRect, _ message: String, line: UInt = #line) {
        let isSame = abs(one.minX - other.minX) < 1 && abs(one.minY - other.minY) < 1
            && abs(one.maxX - other.maxX) < 1 && abs(one.maxY - other.maxY) < 1
        XCTAssertTrue(isSame, "\(message): \(one) isn't \(other)", line: line)
    }

    /// On iPhone the picture turns as it grows, in a screen that stays
    /// upright, and the screen turns only under a picture that covers it. So
    /// its middle moves in a straight line, it never leaves the screen, and
    /// each time the screen has another shape the picture already fills it.
    private func assertTurns(_ frames: [CGRect], _ screens: [CGSize], from start: CGRect, to end: CGRect,
                             _ message: String, line: UInt = #line) {
        XCTAssertGreaterThan(frames.count, 5, message, line: line)
        let sign: CGFloat = end.midY >= start.midY ? 1 : -1
        var last = start.midY
        for (index, (frame, screen)) in zip(frames, screens).enumerated() {
            if screen.width > screen.height {
                let isWhole = abs(frame.width - screen.width) < 1 && abs(frame.height - screen.height) < 1
                XCTAssertTrue(isWhole, "\(message): frame \(index) is \(frame) in a turned screen", line: line)
                guard isWhole else { return }
                continue
            }
            let isStraight = (frame.midY - last) * sign > -1 && (frame.midY - end.midY) * sign < 1
                && frame.midX > min(start.midX, end.midX) - 1 && frame.midX < max(start.midX, end.midX) + 1
            XCTAssertTrue(isStraight, "\(message): frame \(index) is \(frame), on its way from \(start) to \(end)", line: line)
            guard isStraight else { return }
            last = frame.midY
        }
    }

    /// Whether opening full screen turns this device.
    private var turnsForFullScreen: Bool {
        #if os(iOS)
        PlayerOrientationCoordinator.shared.openingSide != nil
        #else
        false
        #endif
    }

    /// Each edge only ever goes one way, from where it was to where it's
    /// going: no jump, no overshoot, nothing drawn outside the two.
    private func assertSmooth(_ frames: [CGRect], from start: CGRect, to end: CGRect, _ message: String, line: UInt = #line) {
        XCTAssertGreaterThan(frames.count, 5, message, line: line)
        let edges: [(String, (CGRect) -> CGFloat)] = [("left", \.minX), ("top", \.minY), ("right", \.maxX), ("bottom", \.maxY)]
        for (name, edge) in edges {
            let sign: CGFloat = edge(end) >= edge(start) ? 1 : -1
            var last = edge(start)
            for (index, frame) in frames.enumerated() {
                let now = edge(frame)
                if (now - last) * sign < -1 || (now - edge(end)) * sign > 1 {
                    XCTFail("\(message): the \(name) edge went from \(last) to \(now) in frame \(index), on its way from \(edge(start)) to \(edge(end))", line: line)
                    return
                }
                last = now
            }
        }
    }

    /// The picture is exactly over its slot wherever that is, against the
    /// status bar or the tab bar included, and grows and shrinks in a
    /// straight line.
    func testThePictureKeepsToASlotAtEachEdge() async throws {
        for place in EdgePage.Place.allCases {
            let channel = Channel(file: try file(), titles: 1_000)
            let window = try await show(channel, page: EdgePage(place: place))
            channel.playback.press(channel: "clips")
            try await wait("a first picture") { channel.playback.hasPicture }
            channel.playback.player?.vividPlaybackController.pause()
            window.layoutIfNeeded()
            let marker = try XCTUnwrap(views(of: Marker.self, in: window).first)
            let surface = try XCTUnwrap(surfaces(in: window).first)
            let home = shown(marker, in: window)
            print("[LIVE] \(place) window=\(window.bounds.size) safe=\(window.safeAreaInsets) slot=\(home) picture=\(shown(surface, in: window))")
            assertSame(shown(surface, in: window), home, "\(place) preview")

            let turns = turnsForFullScreen
            let upright = window.bounds
            let growing = Frames(in: window) { [unowned self] in self.shown(surface, in: window) }
            channel.playback.expand()
            try await wait("full screen") { channel.playback.phase == .fullScreen }
            // The status bar goes once it's there, and mustn't move it.
            try await Task.sleep(for: .milliseconds(250))
            let grown = growing.stop()
            if turns {
                assertTurns(grown, growing.screens, from: home, to: upright, "\(place) growing")
                XCTAssertGreaterThan(window.bounds.width, window.bounds.height, "the screen has turned")
            } else {
                assertSmooth(grown, from: home, to: window.bounds, "\(place) growing")
            }
            window.layoutIfNeeded()
            assertSame(shown(surface, in: window), window.bounds, "\(place) full screen")

            let shrinking = Frames(in: window) { [unowned self] in self.shown(surface, in: window) }
            channel.playback.returnToPreview()
            try await wait("the preview") { channel.playback.phase == .preview }
            try await Task.sleep(for: .milliseconds(100))
            let shrunk = shrinking.stop()
            if turns {
                assertTurns(shrunk, shrinking.screens, from: upright, to: home, "\(place) shrinking")
            } else {
                assertSmooth(shrunk, from: upright, to: home, "\(place) shrinking")
            }
            XCTAssertEqual(window.bounds.size, upright.size)
            window.layoutIfNeeded()
            assertSame(shown(surface, in: window), home, "\(place) back in its place")
            channel.playback.stop()
            window.isHidden = true
            window.rootViewController = nil
        }
    }

    #if os(iOS)
    /// An iPad can be turned, and its window resized, at full screen. The
    /// picture fills whatever the window is, and finds its place again on the
    /// way back. iPhone's own turn is in the test above.
    func testFullScreenFillsAWindowThatChangesShape() async throws {
        try XCTSkipIf(turnsForFullScreen, "iPhone turns its window itself")
        let channel = Channel(file: try file(), titles: 1_000)
        let window = try await show(channel, page: EdgePage(place: .top))
        let upright = window.frame
        channel.playback.press(channel: "clips")
        try await wait("a first picture") { channel.playback.hasPicture }
        channel.playback.player?.vividPlaybackController.pause()
        window.layoutIfNeeded()
        let surface = try XCTUnwrap(surfaces(in: window).first)
        let marker = try XCTUnwrap(views(of: Marker.self, in: window).first)
        let home = shown(marker, in: window)

        channel.playback.expand()
        try await wait("full screen") { channel.playback.phase == .fullScreen }
        window.frame = CGRect(x: 0, y: 0, width: upright.height, height: upright.width)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        assertSame(shown(surface, in: window), window.bounds, "turned")
        XCTAssertEqual(surfaces(in: window).count, 1)

        window.frame = upright
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        assertSame(shown(surface, in: window), window.bounds, "turned back")
        channel.playback.returnToPreview()
        try await wait("the preview") { channel.playback.phase == .preview }
        window.layoutIfNeeded()
        assertSame(shown(try XCTUnwrap(views(of: Marker.self, in: window).first), in: window), home, "the page is as it was")
        assertSame(shown(surface, in: window), home, "back in its place")
    }
    #endif

    /// The page mirrors, and the picture goes to wherever its slot went.
    func testRightToLeftThePictureStillFindsItsPlace() async throws {
        let channel = Channel(file: try file(), titles: 1_000)
        let window = try await show(channel, direction: .rightToLeft)
        channel.playback.press(channel: "clips")
        try await wait("a first picture") { channel.playback.hasPicture }
        channel.playback.player?.vividPlaybackController.pause()
        window.layoutIfNeeded()
        let marker = try XCTUnwrap(views(of: Marker.self, in: window).first)
        let surface = try XCTUnwrap(surfaces(in: window).first)
        let place = shown(marker, in: window)
        XCTAssertGreaterThan(place.minX, slot.minX + 1, "the page has mirrored")
        XCTAssertEqual(shown(surface, in: window).minX, place.minX, accuracy: 1)
        XCTAssertEqual(shown(surface, in: window).minY, place.minY, accuracy: 1)
        XCTAssertEqual(shown(surface, in: window).width, place.width, accuracy: 1)
        channel.playback.expand()
        try await wait("full screen") { channel.playback.phase == .fullScreen }
        window.layoutIfNeeded()
        XCTAssertEqual(shown(surface, in: window).minX, 0, accuracy: 1)
        XCTAssertEqual(shown(surface, in: window).width, window.bounds.width, accuracy: 1)
    }

    /// Back pressed while the picture is still growing turns it round.
    func testTurningRoundHalfWay() async throws {
        let channel = Channel(file: try file(), titles: 1_000)
        _ = try await show(channel)
        channel.playback.press(channel: "clips")
        try await wait("a first picture") { channel.playback.hasPicture }
        channel.playback.player?.vividPlaybackController.pause()
        channel.playback.expand()
        try await Task.sleep(for: .milliseconds(120))
        channel.playback.returnToPreview()
        try await wait("the preview") { channel.playback.phase == .preview }
        XCTAssertFalse(channel.playback.fillsScreen)
        try await Task.sleep(for: .seconds(1.2))
        XCTAssertEqual(channel.playback.phase, .preview, "the overtaken move changes nothing later")
        XCTAssertEqual(channel.playback.player?.vividEngine.displayMatching, .deferred)
    }

    // MARK: Left playing

    /// `TEST_RUNNER_LIVE_TITLES` sets how many titles, for a longer run.
    func testAChannelLeftPlayingLeavesNothingBehind() async throws {
        let count = ProcessInfo.processInfo.environment["LIVE_TITLES"].flatMap(Int.init) ?? 10
        let channel = Channel(file: try file(), titles: 100_000)
        let window = try await show(channel)
        channel.playback.press(channel: "clips")
        var early: Double = 0
        var worst = 0.0
        var seen = 0
        while seen < count {
            let programme = channel.playback.programme?.id
            try await wait("title \(seen) plays") { channel.playback.hasPicture }
            try await wait("title \(seen) ends", seconds: 30) { channel.playback.programme?.id != programme }
            seen += 1
            let next = try XCTUnwrap(channel.playback.programme)
            worst = max(worst, abs(Date.now.timeIntervalSince(next.start)))
            if seen == min(20, count / 2) { early = Self.megabytes() }
        }
        XCTAssertEqual(channel.players, 1, "one player for the whole run")
        XCTAssertEqual(surfaces(in: window).count, 1)
        XCTAssertNil(channel.playback.failure)
        XCTAssertLessThan(worst, LivePlayback.timetableSlack + 10, "it keeps up with the timetable")
        let grown = Self.megabytes() - early
        try await wait("every core but the last two has gone") { channel.cores.dropLast(2).allSatisfy { $0.object == nil } }
        print("[LIVE] titles=\(seen) loads=\(channel.opened.count) worst drift=\(worst) s grown=\(grown) MB")
        XCTAssertLessThan(grown, 60)

        // Declared, then set: `weak let` needs Swift 6.3 and CI builds with 6.2.
        weak var player: PlayerViewModel?
        player = channel.playback.player
        channel.playback.stop()
        try await wait("the player goes when Live stops") { player == nil }
        XCTAssertTrue(surfaces(in: window).isEmpty)
    }

    private static func megabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
}
