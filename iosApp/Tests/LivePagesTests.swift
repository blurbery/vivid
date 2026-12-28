#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// Live's pages on iPhone, iPad and iPhone Duo: what survives a fold, what a
/// late or refused answer leaves behind, and what VoiceOver and a keyboard
/// find on the wide guide.
@MainActor
final class LivePagesTests: XCTestCase {
    private var standIn: LivePageStandIn!

    override func setUp() async throws {
        standIn = LivePageStandIn()
        LiveAddSearch.catalogueForTesting = standIn.catalogue
    }

    override func tearDown() async throws {
        LiveAddSearch.catalogueForTesting = nil
        standIn.cleanUp()
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<600 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Still waiting: \(what)")
    }

    private func window(_ size: CGSize, root: some View) async throws -> UIWindow {
        let window = UIWindow(windowScene: try await TestWindowScene.connected())
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        return window
    }

    // MARK: Folding and resizing

    func testTheSameSheetStaysOpenAcrossBothLayouts() async throws {
        let desk = LiveDesk()
        let window = try await window(CGSize(width: 1000, height: 800), root: LivePage(desk: desk).environment(AppRouter()))
        desk.sheet = .add
        try await wait("the sheet") { window.rootViewController?.presentedViewController != nil }
        let sheet = try XCTUnwrap(window.rootViewController?.presentedViewController)
        for width in [500.0, 1000, 500] {
            window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(900))
            XCTAssertTrue(window.rootViewController?.presentedViewController === sheet, "\(width)")
            XCTAssertEqual(desk.sheet?.id, "add")
        }
    }

    // MARK: What loads late

    func testASearchForgetsThePickThatWasLoading() async throws {
        let search = LiveAddSearch()
        for change in [{ search.query = "dune" }, { search.kind = .person }] {
            standIn.hold()
            search.pick(LivePageStandIn.candidate("slow"), in: standIn.store)
            XCTAssertNotNil(search.loading)
            change()
            XCTAssertNil(search.loading)
            standIn.release()
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertFalse(search.showsSetup)
            XCTAssertNil(search.draft)
        }
        // A space at the end is the same search.
        standIn.hold()
        search.pick(LivePageStandIn.candidate("wanted"), in: standIn.store)
        search.query += " "
        standIn.release()
        try await wait("the set-up") { search.showsSetup }
        XCTAssertEqual(search.draft?.candidate.name, "wanted")
    }

    // MARK: A save that's turned down

    func testASaveSaysWhyItWasTurnedDown() async throws {
        let store: LiveStore = standIn.store
        try await standIn.add((1...9).map { "c\($0)" })
        let mine = try await store.draft(for: LivePageStandIn.candidate("mine"))
        let same = try await store.draft(for: LivePageStandIn.candidate("theirs"))
        let theirs = try await standIn.add(["theirs"])
        XCTAssertEqual(LiveSetupSave.save(mine, options: LiveOptions(), in: store), .failure(.full))
        XCTAssertEqual(LiveSetupSave.save(same, options: LiveOptions(), in: store), .failure(.alreadyAdded))
        // Edited here, and removed on another device before Done.
        let channel = try XCTUnwrap(theirs.first)
        let edit = try await store.draft(editing: channel)
        store.remove(channel.id)
        XCTAssertEqual(LiveSetupSave.save(edit, options: LiveOptions(name: "New"), in: store), .failure(.unavailable))
        // Room again: the draft that was kept saves with its choices.
        guard case .success(let saved) = LiveSetupSave.save(mine, options: LiveOptions(name: "Mine"), in: store) else {
            return XCTFail("Not saved")
        }
        XCTAssertEqual(saved.name, "Mine")
    }

    // MARK: Nothing left to watch

    private func draft(watched: Bool) -> LiveDraft {
        var episodes = standIn.lineup.episodes["s0"] ?? []
        for index in episodes.indices { episodes[index].isWatched = watched }
        let title = LiveTitle(id: "s0", kind: .series, title: "Series 0")
        return LiveDraft(candidate: LiveCandidate(source: .series(id: "s0"), name: "Series 0"), titles: [title], episodes: episodes,
                         count: episodes.count, totalSeconds: 40000, seed: 1, anchor: .now)
    }

    func testUnwatchedOnlyCountsNothingWhenAllIsWatched() {
        let zero = String(localized: "\(0) episodes")
        XCTAssertEqual(LiveSetupPage.size(of: draft(watched: true), unwatchedOnly: true), zero)
        XCTAssertNotEqual(LiveSetupPage.size(of: draft(watched: true), unwatchedOnly: false), zero)
        XCTAssertEqual(LiveSetupPage.size(of: draft(watched: false), unwatchedOnly: true),
                       LiveSetupPage.size(of: draft(watched: false), unwatchedOnly: false))
    }

    func testALineUpWithNothingToPlayLosesItsTimes() async throws {
        let canvas = LiveLineUpCanvas()
        let natural = ["a", "b"].map { LiveLineUpCanvas.Entry(tag: $0) }
        let planned = ["b", "a"].map { LiveLineUpCanvas.Entry(tag: $0, programmeID: "c@\($0)", time: "On now", spoken: $0) }
        let metrics = LiveLineUpMetrics(layout: .wide, textSize: 12)
        func show(_ planned: [LiveLineUpCanvas.Entry]) {
            canvas.configure(natural: natural, planned: planned, isSeries: false, metrics: metrics, mirrored: false, reduceMotion: true)
        }
        let window = try await window(CGSize(width: 400, height: 400), root: Color.black)
        canvas.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
        show(planned)
        window.addSubview(canvas)
        canvas.layoutIfNeeded()
        // Each card is a view holding its ring second and its words last.
        func words() -> [CGFloat] { canvas.subviews.compactMap { $0.subviews.last?.alpha } }
        func rings() -> Int { canvas.subviews.filter { $0.subviews.count > 1 && !$0.subviews[1].isHidden }.count }
        try await wait("the times") { words() == [1, 1] }
        XCTAssertEqual(rings(), 1)
        show([])
        XCTAssertEqual(words(), [0, 0])
        XCTAssertEqual(rings(), 0)
        XCTAssertEqual(canvas.liftOff().map(\.programmeID), [nil, nil])
        canvas.land()
        // Turned off again half-way, the times come back once and stay.
        show(planned)
        show([])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(words(), [0, 0])
        show(planned)
        try await wait("the times again") { words() == [1, 1] }
    }

    // MARK: The headline

    func testAReplacementEpisodeIsAnotherHeadline() {
        let title = LiveTitle(id: "s0", kind: .series, title: "Series 0", logoURL: "logo")
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func subject(_ episode: Int) -> LiveWideSubject {
            let episode = LiveEpisode(id: "e\(episode)", seriesID: "s0", season: 1, number: episode, title: "Episode \(episode)")
            return LiveWideSubject(LiveProgramme(channelID: "series.s0", start: start, end: start.addingTimeInterval(1800),
                                                 title: title, episode: episode), channel: nil)
        }
        // Another episode in the same place has the same programme ID.
        XCTAssertEqual(subject(1).programme.id, subject(2).programme.id)
        XCTAssertNotEqual(LiveWideHeadline.Key(subject: subject(1), route: "a"), .init(subject: subject(2), route: "a"))
        XCTAssertNotEqual(LiveWideHeadline.Key(subject: subject(1), route: "a"), .init(subject: subject(1), route: "b"))
        XCTAssertEqual(LiveWideHeadline.Key(subject: subject(1), route: "a"), .init(subject: subject(1), route: "a"))
    }

    // MARK: The wide guide

    private func wideGuide(_ count: Int, width: CGFloat = 1032) -> LiveWideGuideView {
        let guide = LiveWideGuideView(metrics: .pad(width: width))
        let channels = (0..<count).map { LiveChannel(source: .studio(brandID: "b\($0)"), sourceName: "Channel \($0)", seed: 1, anchor: .now) }
        let first = Date.now.addingTimeInterval(-600)
        guide.readTitles = { _ in
            channels.enumerated().map { index, channel in
                var start = first
                let programmes = (0..<60).map { place in
                    let end = start.addingTimeInterval(Double(30 + index * 7) * 60)
                    defer { start = end }
                    return LiveProgramme(channelID: channel.id, start: start, end: end,
                                         title: LiveTitle(id: "\(place)", kind: .movie, title: "Film \(index).\(place)"), episode: nil)
                }
                return LiveGuideRow(id: channel.id, name: channel.name, status: .ready, programmes: programmes)
            }
        }
        guide.frame = CGRect(x: 0, y: 0, width: width, height: 600)
        guide.layoutIfNeeded()
        guide.update(content: LiveWideGuideContent(
            channels: channels.map { .init(channel: $0, status: .ready, revision: 0) }, showsAdd: count < 10, tunedChannelID: nil))
        return guide
    }

    /// Where a hardware keyboard's focus can land, top to bottom.
    private func focusFrames(_ guide: LiveWideGuideView) -> [CGRect] {
        func all(_ view: UIView) -> [UIView] { view.subviews.flatMap { [$0] + all($0) } }
        return all(guide.scrollView).filter { $0 !== guide.scrollView && $0.canBecomeFocused }.map(\.frame).sorted { $0.minY < $1.minY }
    }

    func testKeyboardFocusFollowsTheRowsWhenTheirSizeChanges() {
        let guide = wideGuide(10)
        for metrics in [LiveGuideMetrics.duo(width: 900), .pad(width: 1376), .duo(width: 750)] {
            guide.update(metrics: metrics)
            let frames = focusFrames(guide)
            XCTAssertEqual(frames.count, 10)
            for (index, frame) in frames.enumerated() {
                XCTAssertEqual(frame, metrics.channelFocusFrame.offsetBy(dx: 0, dy: metrics.rowTop(index)), "Row \(index)")
            }
        }
    }

    private func elements(_ guide: LiveWideGuideView) -> [UIAccessibilityElement] {
        (guide.accessibilityElements ?? []).compactMap { $0 as? UIAccessibilityElement }
    }

    private func element(_ name: String, in guide: LiveWideGuideView) throws -> UIAccessibilityElement {
        try XCTUnwrap(elements(guide).first { $0.accessibilityLabel == name })
    }

    func testVoiceOverReachesLaterTitlesAndOpensThem() throws {
        let guide = wideGuide(2)
        var asked: [String] = []
        guide.onRequest = { request in
            switch request {
            case .channel(let id): asked.append(id)
            case .programme(let programme): asked.append(programme.title.title)
            case .edit, .add: asked.append("other")
            }
        }
        let first = try element("Channel 0", in: guide)
        let second = try element("Channel 1", in: guide)
        XCTAssertTrue(first.accessibilityTraits.contains(.adjustable))
        XCTAssertTrue(first.accessibilityValue?.contains("Film 0.0") == true)
        XCTAssertTrue(first.accessibilityActivate())
        XCTAssertEqual(asked, ["studio.b0"])

        first.accessibilityIncrement()
        first.accessibilityIncrement()
        // The third title, 50 minutes away, when the second channel has been
        // on its second title for a while.
        XCTAssertTrue(first.accessibilityValue?.contains("Film 0.2") == true, first.accessibilityValue ?? "")
        XCTAssertTrue(second.accessibilityValue?.contains("Film 1.1") == true, second.accessibilityValue ?? "")
        XCTAssertGreaterThan(guide.canvas.offset.x, 50)
        _ = first.accessibilityActivate()
        XCTAssertEqual(asked.last, "Film 0.2")

        // Down again, a title at a time, to now.
        first.accessibilityDecrement()
        XCTAssertTrue(first.accessibilityValue?.contains("Film 0.1") == true)
        first.accessibilityDecrement()
        XCTAssertTrue(first.accessibilityValue?.contains("Film 0.0") == true)
        XCTAssertEqual(guide.canvas.offset.x, 0)
        first.accessibilityDecrement()
        XCTAssertEqual(guide.canvas.offset.x, 0)
        // The very last title can be reached, past where the guide scrolls.
        for _ in 0..<70 { first.accessibilityIncrement() }
        XCTAssertTrue(first.accessibilityValue?.contains("Film 0.59") == true, first.accessibilityValue ?? "")
    }

    func testVoiceOverSaysWhatIsOnWhereTheGuideIsScrolled() throws {
        let guide = wideGuide(1)
        let channel = try element("Channel 0", in: guide)
        XCTAssertTrue(guide.accessibilityScroll(.left))
        XCTAssertFalse(channel.accessibilityValue?.contains("Film 0.0") == true)
        var asked: LiveProgramme?
        guide.onRequest = { if case .programme(let programme) = $0 { asked = programme } }
        _ = channel.accessibilityActivate()
        XCTAssertGreaterThan(try XCTUnwrap(asked).start, .now)
        // The clock goes back to now.
        XCTAssertEqual(elements(guide).count, 3)
    }
}
#endif
