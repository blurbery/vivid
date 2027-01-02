#if os(tvOS)
import XCTest
@testable import VividTV

/// How the remote moves through a playlist's guide on Apple TV, and through
/// Edit Order.
@MainActor
final class LivePlaylistGuideNavigationTests: XCTestCase {
    private typealias Navigation = LivePlaylistGuideNavigation
    private typealias Focus = LivePlaylistGuideFocus

    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func programme(_ channel: String, _ from: Int, _ to: Int) -> LiveProgramme {
        LiveProgramme(channelID: channel, start: now.addingTimeInterval(Double(from) * 60), end: now.addingTimeInterval(Double(to) * 60),
                      title: LiveTitle(id: "\(channel)\(from)", kind: .movie, title: "\(channel) \(from)"), episode: nil)
    }

    private lazy var titles: [String: [LiveProgramme]] = [
        "a": [programme("a", -10, 50), programme("a", 50, 140), programme("a", 140, 260)],
        // Nothing known between 40 and 130.
        "b": [programme("b", -10, 40), programme("b", 130, 200)],
        // Nothing on now.
        "d": [programme("d", 60, 120)]
    ]

    /// a, b, a heading, c with no guide, d.
    private var guide: Navigation.Guide {
        let items = [("h0", "### AU ###"), ("a", "A"), ("b", "B"), ("h", "### SPORT ###"), ("c", "C"), ("d", "D")]
        return guide(items.map { LivePlaylistGuideItem(id: $0.0, name: $0.1, kind: $0.0.hasPrefix("h") ? .heading : .broadcast) })
    }

    private func guide(_ items: [LivePlaylistGuideItem]) -> Navigation.Guide {
        let list = LivePlaylistGuideList(items: items), titles = titles
        return Navigation.Guide(list: list, now: now) { row in
            list.item(at: row).flatMap { $0.kind == .heading ? nil : LivePlaylistGuideRow(state: .listed, programmes: titles[$0.id] ?? []) }
        }
    }

    private func long(_ count: Int) -> Navigation.Guide {
        guide((0..<count).map { LivePlaylistGuideItem(id: "n\($0)", name: "\($0)") })
    }

    private func move(_ direction: Navigation.Direction, _ focus: Focus, anchor: Date? = nil, repeats: Int = 0) -> Navigation.Step {
        Navigation.move(direction, from: focus, anchor: anchor, repeats: repeats, in: guide)
    }

    // MARK: Along a row

    func testRightAndLeftAlongARow() {
        let later = titles["a"]!
        var step = move(.right, .channel("a", row: 1))
        XCTAssertEqual(step, .init(result: .focus(.programme(later[1], row: 1)), anchor: later[1].start))
        step = move(.right, .programme(later[1], row: 1))
        XCTAssertEqual(step.result, .focus(.programme(later[2], row: 1)))
        XCTAssertEqual(move(.right, .programme(later[2], row: 1), anchor: now).result, .stay)
        step = move(.left, .programme(later[2], row: 1))
        XCTAssertEqual(step, .init(result: .focus(.programme(later[1], row: 1)), anchor: later[1].start))
        step = move(.left, .programme(later[1], row: 1), anchor: now)
        XCTAssertEqual(step, .init(result: .focus(.channel("a", row: 1)), anchor: nil))
    }

    func testRightPassesOverTimeWithNoGuide() {
        XCTAssertEqual(move(.right, .channel("b", row: 2)).result, .focus(.programme(titles["b"]![1], row: 2)))
        XCTAssertEqual(move(.right, .channel("d", row: 5)).result, .focus(.programme(titles["d"]![0], row: 5)))
        XCTAssertEqual(move(.right, .channel("c", row: 4)).result, .stay)
    }

    func testLeftFromAChannelAsksForTheSidebar() {
        for (id, row) in [("a", 1), ("b", 2), ("c", 4)] {
            XCTAssertEqual(move(.left, .channel(id, row: row)).result, .sidebar)
        }
        // Held, it stops at the channel: the sidebar takes its own press.
        XCTAssertEqual(move(.left, .channel("a", row: 1), repeats: 1).result, .stay)
        XCTAssertEqual(move(.left, .programme(titles["a"]![1], row: 1), repeats: 3).result, .focus(.channel("a", row: 1)))
    }

    // MARK: Round to the top

    func testDownFromTheLastChannelGoesRoundToTheFirst() {
        func down(_ focus: Focus, loops: Bool = true, in guide: Navigation.Guide? = nil) -> Navigation.Step {
            Navigation.move(.down, from: focus, anchor: now, loops: loops, in: guide ?? self.guide)
        }
        XCTAssertEqual(down(.channel("d", row: 5)), .init(result: .focus(.channel("a", row: 1)), anchor: nil), "Past the heading, and back at now")
        XCTAssertEqual(down(.programme(titles["d"]![0], row: 5)).result, .focus(.channel("a", row: 1)))
        XCTAssertEqual(down(.channel("d", row: 5), loops: false).result, .stay)
        XCTAssertEqual(down(.channel("c", row: 4)).result, .focus(.channel("d", row: 5)), "Anywhere else it's only Down")
        XCTAssertEqual(Navigation.move(.up, from: .channel("a", row: 1), anchor: nil, loops: true, in: guide).result, .topBar)
        XCTAssertEqual(down(.channel("n0", row: 0), in: long(1)).result, .stay)
    }

    /// Held, swiped or pressed fast, Down stops at the end.
    func testOnlyAPressAfterARestGoesRound() {
        var loop = TVLiveLoop()
        XCTAssertTrue(loop.takes(isPress: true, at: 10))
        XCTAssertFalse(loop.takes(isPress: true, at: 10.1))
        XCTAssertFalse(loop.takes(isPress: true, at: 10.35), "The rest is since the last one")
        XCTAssertFalse(loop.takes(isPress: false, at: 10.9))
        XCTAssertFalse(loop.takes(isPress: true, at: 11))
        XCTAssertTrue(loop.takes(isPress: true, at: 11.4))
        // A step along the row is a step.
        XCTAssertFalse(loop.takes(isPress: false, at: 13))
        XCTAssertFalse(loop.takes(isPress: true, at: 13.2))
    }

    /// The end leaves room for the words under it, and only where there's more
    /// than a screen.
    func testTheEndOfALongGuide() {
        let metrics = LiveGuideMetrics.television, size = CGSize(width: 1860, height: 582), list = long(40), short = long(3)
        let furthest = metrics.contentSize(rows: 40).height - size.height
        func offset(_ row: Int, in guide: Navigation.Guide) -> CGFloat {
            Navigation.offset(for: .channel("n\(row)", row: row), from: .zero, in: guide, metrics: metrics, viewport: size).y
        }
        XCTAssertEqual(offset(39, in: list), furthest + TVLiveLoop.room)
        XCTAssertLessThanOrEqual(offset(38, in: list), furthest)
        XCTAssertEqual(offset(2, in: short), 0)
        XCTAssertTrue(Navigation.isAtEnd(.channel("n39", row: 39), in: list.list, metrics: metrics, viewport: size))
        XCTAssertFalse(Navigation.isAtEnd(.channel("n38", row: 38), in: list.list, metrics: metrics, viewport: size))
        XCTAssertFalse(Navigation.isAtEnd(.channel("n2", row: 2), in: short.list, metrics: metrics, viewport: size))
    }

    /// Headings after the last channel don't push it off the screen.
    func testTheLastChannelStaysInSightOverHeadings() {
        let metrics = LiveGuideMetrics.television, size = CGSize(width: 1860, height: 582)
        let guide = guide((0..<20).map { LivePlaylistGuideItem(id: "n\($0)", name: "\($0)") }
            + (0..<12).map { LivePlaylistGuideItem(id: "h\($0)", name: "\($0)", kind: .heading) })
        let y = Navigation.offset(for: .channel("n19", row: 19), from: .zero, in: guide, metrics: metrics, viewport: size).y
        XCTAssertEqual(y, 19 * metrics.rowHeight)
        XCTAssertTrue(Navigation.isAtEnd(.channel("n19", row: 19), in: guide.list, metrics: metrics, viewport: size))
    }

    // MARK: Between rows

    func testUpAndDownPassOverHeadings() {
        XCTAssertEqual(move(.down, .channel("b", row: 2)).result, .focus(.channel("c", row: 4)))
        XCTAssertEqual(move(.up, .channel("c", row: 4)).result, .focus(.channel("b", row: 2)))
        // Only a heading is above, so this leaves for the top bar.
        XCTAssertEqual(move(.up, .channel("a", row: 1)).result, .topBar)
        XCTAssertEqual(move(.up, .channel("a", row: 1), repeats: 1).result, .stay)
        XCTAssertEqual(move(.down, .channel("d", row: 5)).result, .stay)
    }

    func testUpAndDownKeepTheMoment() {
        let a = titles["a"]!, b = titles["b"]!
        // 140 minutes on is in b's second title, and back up is where it was.
        var step = move(.down, .programme(a[2], row: 1), anchor: a[2].start)
        XCTAssertEqual(step, .init(result: .focus(.programme(b[1], row: 2)), anchor: a[2].start))
        step = move(.up, .programme(b[1], row: 2), anchor: step.anchor)
        XCTAssertEqual(step.result, .focus(.programme(a[2], row: 1)))
        // 50 minutes on b has nothing known, so the box lands on the channel.
        XCTAssertEqual(move(.down, .programme(a[1], row: 1), anchor: a[1].start).result, .focus(.channel("b", row: 2)))
    }

    // MARK: Holding a direction

    func testAHeldDirectionGathersSpeedInALongList() {
        XCTAssertEqual((0...8).map { Navigation.stride(repeats: $0, count: 50_000) }, Array(repeating: 1, count: 9))
        let strides = (0...60).map { Navigation.stride(repeats: $0, count: 50_000) }
        XCTAssertEqual(strides, strides.sorted())
        XCTAssertEqual(strides.last, 500)
        // A category on a screen or two goes row by row all the way.
        XCTAssertEqual(Navigation.stride(repeats: 500, count: 40), 1)
        XCTAssertEqual(Navigation.stride(repeats: 500, count: 200), 3)

        for count in [300, 5_000, 50_000] {
            let guide = long(count)
            var focus = Focus.channel("n0", row: 0), repeats = 0
            while focus.row < count - 1, repeats < 1_000 {
                repeats += 1
                guard case .focus(let next) = Navigation.move(.down, from: focus, anchor: nil, repeats: repeats, in: guide).result else {
                    return XCTFail("It stopped at \(focus.row) of \(count)")
                }
                XCTAssertGreaterThan(next.row, focus.row)
                focus = next
            }
            // At about eight a second.
            XCTAssertLessThan(Double(repeats) * 0.13, 20, "\(count)")
            XCTAssertEqual(Navigation.move(.down, from: focus, anchor: nil, repeats: repeats, in: guide).result, .stay)
        }
    }

    func testAJumpNeverLandsOnAHeadingOrGoesBack() {
        var items = (0..<200).map { LivePlaylistGuideItem(id: "n\($0)", name: "\($0)") }
        for row in 150..<200 { items[row] = LivePlaylistGuideItem(id: "h\(row)", name: "###", kind: .heading) }
        let list = LivePlaylistGuideList(items: items)
        XCTAssertEqual(Navigation.landing(from: 100, by: 70, in: list), 149)
        XCTAssertNil(Navigation.landing(from: 149, by: 10, in: list))
        XCTAssertEqual(Navigation.landing(from: 20, by: -300, in: list), 0)
        XCTAssertNil(Navigation.landing(from: 0, by: -1, in: list))
        XCTAssertNil(Navigation.landing(from: 0, by: 1, in: .empty))
    }

    // MARK: Keeping its place

    func testTheBoxStaysOnSomething() {
        let guide = guide, a = titles["a"]!
        XCTAssertEqual(Navigation.settle(.channel("b", row: 0), in: guide), .channel("b", row: 2))
        XCTAssertEqual(Navigation.settle(.programme(a[1], row: 1), in: guide), .programme(a[1], row: 1))
        // It has started, so it's what's on.
        var started = guide
        started.now = a[1].start.addingTimeInterval(5)
        XCTAssertEqual(Navigation.settle(.programme(a[1], row: 1), in: started), .channel("a", row: 1))
        // Gone: the one playing, or the one in its place.
        XCTAssertEqual(Navigation.settle(.channel("z", row: 3), in: guide, preferred: "d"), .channel("d", row: 5))
        XCTAssertEqual(Navigation.settle(.channel("z", row: 3), in: guide, preferred: "y"), .channel("c", row: 4))
        XCTAssertEqual(Navigation.settle(nil, in: guide), .channel("a", row: 1))
        XCTAssertNil(Navigation.settle(nil, in: self.guide([])))
    }

    func testTheGuideFollowsTheBox() {
        let metrics = LivePlaylistGuideMetrics.television.guide, viewport = CGSize(width: 1860, height: 582)
        let guide = long(50_000)
        func offset(_ row: Int, from y: CGFloat) -> CGFloat {
            Navigation.offset(for: .channel("n\(row)", row: row), from: CGPoint(x: 0, y: y), in: guide, metrics: metrics, viewport: viewport).y
        }
        XCTAssertEqual(offset(4, from: 0), 0)
        XCTAssertEqual(offset(6, from: 0), 84 * 2)
        XCTAssertEqual(offset(100, from: 84 * 98), 84 * 98)
        XCTAssertEqual(offset(97, from: 84 * 98), 84 * 97)
        XCTAssertEqual(offset(49_999, from: 0), metrics.contentSize(rows: 50_000).height - 582 + TVLiveLoop.room)
        // A heading comes into view with the first channel under it.
        XCTAssertEqual(Navigation.offset(for: .channel("c", row: 4), from: CGPoint(x: 0, y: 84 * 5), in: self.guide, metrics: metrics,
                                         viewport: CGSize(width: 1860, height: 58 + 9 + 28 + 84 * 2)).y, 84 * 3)
        // Later titles come to rest where they do for Vivid's own channels.
        let last = titles["a"]![2]
        let far = Navigation.offset(for: .programme(last, row: 1), from: .zero, in: self.guide, metrics: metrics,
                                    viewport: CGSize(width: 1000, height: 582))
        XCTAssertEqual(far.x, 140 * 5.5 - TVLiveGuideNavigation.lead, accuracy: 0.01)
    }

    // MARK: Edit Order

    func testHeldMovedAndLetGo() {
        var remote = LiveEditOrderRemote()
        XCTAssertEqual(remote.handle(.selectDown, row: 3, id: "x", count: 5), .pickUp("x"))
        XCTAssertEqual(remote.handle(.up, row: 3, id: "x", count: 5), .carry("x", to: 2))
        XCTAssertEqual(remote.handle(.selectUp, row: 2, id: "x", count: 5), .putDown("x"))
        XCTAssertNil(remote.lifted)
        XCTAssertEqual(remote.handle(.up, row: 2, id: "x", count: 5), .moveBox(to: 1))
        XCTAssertEqual(remote.handle(.back, row: 1, id: "y", count: 5), .leave)
    }

    func testPickedUpCarriedAndPressedDown() {
        var remote = LiveEditOrderRemote()
        _ = remote.handle(.selectDown, row: 3, id: "x", count: 5)
        XCTAssertEqual(remote.handle(.selectUp, row: 3, id: "x", count: 5), .stay)
        XCTAssertEqual(remote.lifted, "x")
        XCTAssertEqual(remote.handle(.down, row: 3, id: "x", count: 5), .carry("x", to: 4))
        XCTAssertEqual(remote.handle(.down, row: 4, id: "x", count: 5), .stay)
        XCTAssertEqual(remote.handle(.selectDown, row: 4, id: "x", count: 5), .putDown("x"))
        // The same press coming up does nothing more.
        XCTAssertEqual(remote.handle(.selectUp, row: 4, id: "x", count: 5), .stay)
        XCTAssertNil(remote.lifted)
    }

    /// A long list with Up or Down held: it goes by more than a row, and
    /// stops at either end.
    func testCarriedByMoreThanARow() {
        var remote = LiveEditOrderRemote()
        _ = remote.handle(.selectDown, row: 3, id: "x", count: 20)
        XCTAssertEqual(remote.handle(.down, row: 3, id: "x", count: 20, by: 4), .carry("x", to: 7))
        XCTAssertEqual(remote.handle(.down, row: 18, id: "x", count: 20, by: 4), .carry("x", to: 19))
        XCTAssertEqual(remote.handle(.down, row: 19, id: "x", count: 20, by: 4), .stay)
        XCTAssertEqual(remote.handle(.up, row: 2, id: "x", count: 20, by: 4), .carry("x", to: 0))
        XCTAssertEqual(remote.handle(.selectUp, row: 0, id: "x", count: 20), .putDown("x"))
    }

    func testBackTakesItHome() {
        var remote = LiveEditOrderRemote()
        _ = remote.handle(.selectDown, row: 3, id: "x", count: 5)
        _ = remote.handle(.selectUp, row: 3, id: "x", count: 5)
        _ = remote.handle(.up, row: 3, id: "x", count: 5)
        XCTAssertEqual(remote.handle(.back, row: 2, id: "x", count: 5), .takeHome("x", to: 3))
        XCTAssertNil(remote.lifted)
        _ = remote.handle(.selectDown, row: 3, id: "x", count: 5)
        XCTAssertEqual(remote.handle(.back, row: 3, id: "x", count: 5), .putDown("x"))
    }
}
#endif
