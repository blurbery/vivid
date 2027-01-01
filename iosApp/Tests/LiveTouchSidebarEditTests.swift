#if os(iOS)
import SwiftUI
import XCTest
@testable import Vivid

/// Edit Sidebar on iPhone, iPad and iPhone Duo: where a dragged category
/// lands, and what ends a drag without moving anything.
@MainActor
final class LiveTouchSidebarEditTests: XCTestCase {
    private func playlist(_ id: String, _ names: [String], hidesNew: Bool = false) -> LiveSidebarModel.Editing {
        .init(id: id, name: id, categories: names.map { LiveSidebarCategory(id: $0, name: $0, isHidden: false) }, hidesNew: hidesNew)
    }

    private func numbered(_ count: Int) -> [String] { (0..<count).map(String.init) }

    // MARK: Where rows are

    func testARowIsFoundWhereItIsDrawn() {
        let lists = [playlist("one", ["a", "b"], hidesNew: true), playlist("two", ["a"])]
        let layout = LiveTouchSidebarEditLayout(lists, rowHeight: 44, noteHeight: 15)
        XCTAssertEqual(layout.lines.map(\.row), [.playlist("one"), .note("one"), .category("a", in: "one"), .category("b", in: "one"),
                                                 .playlist("two"), .category("a", in: "two")])
        for (index, line) in layout.lines.enumerated() {
            XCTAssertEqual(layout.row(at: line.y), index)
            XCTAssertEqual(layout.row(at: line.y + line.height - 0.5), index)
            XCTAssertEqual(layout.rows(from: line.y, to: line.y + line.height), index..<(index + 1))
        }
        let second = layout.lines[4]
        XCTAssertNil(layout.row(at: second.y - 5), "The room above a playlist is no row's")
        XCTAssertNil(layout.row(at: -1))
        XCTAssertNil(layout.row(at: layout.height))
        XCTAssertEqual(layout.rows(from: -500, to: 5_000), 0..<6)
        XCTAssertTrue(LiveTouchSidebarEditLayout([], rowHeight: 44, noteHeight: 15).rows(from: 0, to: 100).isEmpty)
    }

    // MARK: Where a drag lands

    func testEveryRowMakesRoomForWhereItLands() throws {
        let list = playlist("one", numbered(7))
        for from in 0..<7 {
            for steps in -9...9 {
                var lift = try XCTUnwrap(LiveTouchSidebarLift(String(from), in: list, rowHeight: 44, at: 500))
                XCTAssertEqual(lift.place, from)
                lift.finger = 500 + CGFloat(steps) * 44 + 9
                XCTAssertEqual(lift.place, min(6, max(0, from + steps)))
                // What's on screen as it's let go is the order it's given.
                var order = lift.order
                order.insert(order.remove(at: from), at: lift.place)
                for (index, id) in lift.order.enumerated() where index != from {
                    let drawn = (CGFloat(index) * 44 + lift.room(for: id)) / 44
                    XCTAssertEqual(order[Int(drawn)], id, "from \(from) by \(steps)")
                }
                // It never leaves its own playlist's rows by more than a little.
                XCTAssertGreaterThanOrEqual(CGFloat(from) * 44 + lift.travel, -10)
                XCTAssertLessThanOrEqual(CGFloat(from) * 44 + lift.travel, 6 * 44 + 10)
            }
        }
        XCTAssertNil(LiveTouchSidebarLift("8", in: list, rowHeight: 44, at: 0))
    }

    func testALiftIsGoodForTheListItWasMadeFrom() throws {
        let lift = try XCTUnwrap(LiveTouchSidebarLift("1", in: playlist("one", numbered(4)), rowHeight: 44, at: 0))
        XCTAssertTrue(lift.isStillGood(in: [playlist("two", ["9"]), playlist("one", numbered(4), hidesNew: true)]))
        XCTAssertFalse(lift.isStillGood(in: [playlist("one", numbered(5))]))
        XCTAssertFalse(lift.isStillGood(in: [playlist("one", ["1", "0", "2", "3"])]))
        XCTAssertFalse(lift.isStillGood(in: []))
    }

    // MARK: The list

    private struct Placed: Equatable {
        let id: String
        let playlistID: String
        let place: Int
    }

    private var placed: [Placed] = []
    private var hasRoom = true

    private func makeView(_ lists: [LiveSidebarModel.Editing]) -> LiveTouchSidebarEditView {
        let view = LiveTouchSidebarEditView(frame: CGRect(x: 0, y: 0, width: 284, height: 600))
        view.place = { [weak self] id, playlistID, place, _ in
            guard let self, hasRoom else { return false }
            placed.append(Placed(id: id, playlistID: playlistID, place: place))
            return true
        }
        view.show(lists, typeSize: .large, isRightToLeft: false)
        view.layoutIfNeeded()
        return view
    }

    private func middle(of id: String, in view: LiveTouchSidebarEditView) throws -> CGPoint {
        let line = try XCTUnwrap(view.layout.lines.first { $0.row == .category(id, in: "one") })
        return CGPoint(x: 262, y: line.y + line.height / 2)
    }

    func testADropGivesThePlaceOnceAsItIsLetGo() throws {
        let view = makeView([playlist("one", numbered(6)), playlist("two", ["a", "b"])])
        let start = try middle(of: "1", in: view)
        view.pickUp(at: start)
        view.drag(to: start.y + 44)
        view.drag(to: start.y + 3 * 44)
        XCTAssertTrue(placed.isEmpty)
        view.letGo()
        XCTAssertEqual(placed, [Placed(id: "1", playlistID: "one", place: 4)])
        XCTAssertEqual(view.playlists[0].categories.map(\.id), ["0", "2", "3", "4", "1", "5"])

        // Past its playlist's end it stays among its own.
        let again = try middle(of: "0", in: view)
        view.pickUp(at: again)
        view.drag(to: again.y + 900)
        view.letGo()
        XCTAssertEqual(placed.last, Placed(id: "0", playlistID: "one", place: 5))

        // Let go where it was, it says nothing.
        view.pickUp(at: try middle(of: "3", in: view))
        view.letGo()
        XCTAssertEqual(placed.count, 2)
    }

    func testAPlaceThatCannotBeKeptIsntShown() throws {
        let view = makeView([playlist("one", numbered(6))])
        hasRoom = false
        let start = try middle(of: "1", in: view)
        view.pickUp(at: start)
        view.drag(to: start.y + 3 * 44)
        view.letGo()
        XCTAssertTrue(placed.isEmpty)
        XCTAssertEqual(view.playlists[0].categories.map(\.id), numbered(6))
    }

    func testAListThatChangesUnderADragEndsItAndMovesNothing() throws {
        let view = makeView([playlist("one", numbered(6))])
        let start = try middle(of: "1", in: view)
        view.pickUp(at: start)
        view.drag(to: start.y + 88)
        // Another device's order, with the finger still down.
        view.show([playlist("one", ["5", "4", "3", "2", "1", "0"])], typeSize: .large, isRightToLeft: false)
        XCTAssertNil(view.held)
        view.letGo()
        XCTAssertTrue(placed.isEmpty)
        XCTAssertEqual(view.playlists[0].categories.map(\.id), ["5", "4", "3", "2", "1", "0"])
        // A category hidden elsewhere changes no place, so the drag goes on.
        view.pickUp(at: try middle(of: "4", in: view))
        var same = playlist("one", ["5", "4", "3", "2", "1", "0"]).categories
        same[0].isHidden = true
        view.show([.init(id: "one", name: "one", categories: same, hidesNew: false)], typeSize: .large, isRightToLeft: false)
        XCTAssertNotNil(view.held)
        // The iPhone Duo folds.
        view.frame.size = CGSize(width: 272, height: 400)
        view.layoutIfNeeded()
        XCTAssertNil(view.held)
        XCTAssertTrue(placed.isEmpty)
    }

    /// Another device puts the playlist somewhere else in the list. The finger
    /// is measured from where the row was, so the drag ends there.
    func testAPlaylistThatMovesUnderADragEndsIt() throws {
        let one = playlist("one", numbered(6)), other = playlist("two", (0..<100).map { "b\($0)" })
        let view = makeView([other, one])
        view.contentOffset.y = 4_200
        let start = try middle(of: "4", in: view)
        view.pickUp(at: start)
        XCTAssertNotNil(view.held)
        view.show([one, other], typeSize: .large, isRightToLeft: false)
        XCTAssertNil(view.held)
        view.letGo()
        XCTAssertTrue(placed.isEmpty)
    }

    /// The list can change between a finger going down and coming up. Then it
    /// isn't a press on whatever is there now.
    func testAPressIsOnlyForWhatItBeganOn() throws {
        var flipped: [String] = []
        let view = makeView([playlist("one", numbered(4))]), point = try middle(of: "1", in: view)
        view.setHidden = { isHidden, id, _ in
            flipped.append(id + (isHidden ? " hidden" : " shown"))
            return true
        }
        XCTAssertTrue(view.pressBegan(at: point))
        view.pressEnded(at: point)
        XCTAssertEqual(flipped, ["1 hidden"])
        // Another category is there.
        XCTAssertTrue(view.pressBegan(at: point))
        view.show([playlist("one", ["1", "0", "2", "3"])], typeSize: .large, isRightToLeft: false)
        view.pressEnded(at: point)
        // The same one, which another device has hidden.
        XCTAssertTrue(view.pressBegan(at: point))
        view.show([.init(id: "one", name: "one", categories: ["1", "0", "2", "3"].map { LiveSidebarCategory(id: $0, name: $0, isHidden: $0 == "0") }, hidesNew: false)],
                  typeSize: .large, isRightToLeft: false)
        view.pressEnded(at: point)
        // Nor does a finger that came down nowhere press anything.
        XCTAssertFalse(view.pressBegan(at: CGPoint(x: 100, y: 5)))
        view.pressEnded(at: point)
        XCTAssertEqual(flipped, ["1 hidden"])
        XCTAssertTrue(view.pressBegan(at: point))
        view.pressEnded(at: point)
        XCTAssertEqual(flipped, ["1 hidden", "0 shown"])
    }

    /// VoiceOver isn't told a press worked when there was no room for it.
    func testARefusedPressSaysSo() throws {
        let view = makeView([playlist("one", numbered(4))])
        let row = try XCTUnwrap(view.subviews.compactMap { $0 as? LiveTouchSidebarEditRow }.first { $0.accessibilityLabel == "1" })
        XCTAssertTrue(row.accessibilityActivate())
        view.setHidden = { _, _, _ in false }
        XCTAssertFalse(row.accessibilityActivate())
    }

    func testOnlyTheRowsNearThePanelExistAndTheHeldOneStays() throws {
        let view = makeView([playlist("one", numbered(2_000))])
        XCTAssertLessThan(view.subviews.filter { $0 is LiveTouchSidebarEditRow }.count, 60)
        let start = try middle(of: "2", in: view)
        let row = try XCTUnwrap(view.subviews.compactMap { $0 as? LiveTouchSidebarEditRow }.first { $0.accessibilityLabel == "2" })
        view.pickUp(at: start)
        view.contentOffset.y = 30_000
        view.drag(to: 300)
        XCTAssertTrue(row.superview === view, "The row that's held is still the same one")
        XCTAssertFalse(row.isHidden)
        XCTAssertTrue(row.frame.intersects(view.bounds), "And it's where the finger is: \(row.frame)")
        XCTAssertLessThan(view.subviews.filter { $0 is LiveTouchSidebarEditRow }.count, 60)
        XCTAssertNotNil(view.held)
        let lift = try XCTUnwrap(view.held)
        view.letGo()
        XCTAssertEqual(placed, [Placed(id: "2", playlistID: "one", place: lift.place)])
        XCTAssertGreaterThan(lift.place, 600)
        XCTAssertEqual(view.contentOffset.y, 30_000)
    }
}
#endif
