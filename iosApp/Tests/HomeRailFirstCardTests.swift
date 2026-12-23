// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
import Observation
import SwiftUI
import UIKit
import XCTest
@testable import Vivid

/// A Home rail when its titles change: at rest it shows a new first card,
/// and once scrolled it stays where the viewer left it.
@MainActor
final class HomeRailFirstCardTests: XCTestCase {
    @Observable
    @MainActor
    final class Row {
        var section: ResolvedSection
        init(_ section: ResolvedSection) { self.section = section }
    }

    private struct Host: View {
        let row: Row
        let direction: LayoutDirection
        var body: some View {
            HomeFeedRow(section: row.section).environment(\.layoutDirection, direction)
        }
    }

    private func section(_ ids: [String]) throws -> ResolvedSection {
        let items = try ids.map {
            try JSONDecoder().decode(SectionItem.self, from: Data(
                "{\"contentId\":\"\($0)\",\"type\":\"movie\",\"title\":\"Sample \($0)\"}".utf8
            ))
        }
        return ResolvedSection(id: "trending", sectionType: "trending", title: "Synthetic", featured: nil,
                               itemLimit: nil, totalCount: nil, isCustom: nil, customized: nil, items: items)
    }

    private func rail(in view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { self.rail(in: $0) }.first
    }

    private func settle(_ window: UIWindow) async throws {
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        window.layoutIfNeeded()
    }

    private func show(
        _ row: Row, direction: LayoutDirection = .leftToRight, settled: Bool = true
    ) async throws -> (window: UIWindow, rail: UIScrollView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window.rootViewController = UIHostingController(
            rootView: Host(row: row, direction: direction)
                .environment(AppRouter()).environmentObject(OverlayPrefsStore())
        )
        window.isHidden = false
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        if settled { try await settle(window) }
        return (window, try XCTUnwrap(rail(in: window)))
    }

    /// How far the rail is from its first card. UIKit's offset always counts
    /// from the left, so a right-to-left rail starts at its largest one.
    private func distance(_ rail: UIScrollView, _ direction: LayoutDirection) -> CGFloat {
        direction == .leftToRight
            ? rail.contentOffset.x + rail.adjustedContentInset.left
            : rail.contentSize.width + rail.adjustedContentInset.right - rail.bounds.width - rail.contentOffset.x
    }

    // MARK: - On screen

    func testARailAtItsStartShowsANewFirstCard() async throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            let row = Row(try section(["a", "b", "c", "d", "e", "f"]))
            let (window, rail) = try await show(row, direction: direction)
            XCTAssertEqual(distance(rail, direction), 0, accuracy: 1)

            row.section = try section(["new", "a", "b", "c", "d", "e", "f"])
            try await settle(window)
            XCTAssertEqual(distance(rail, direction), 0, accuracy: 1, "the new card must not sit off screen")

            // The last title moving to the front is the same case.
            row.section = try section(["f", "new", "a", "b", "c", "d", "e"])
            try await settle(window)
            XCTAssertEqual(distance(rail, direction), 0, accuracy: 1)
        }
    }

    func testAListThatChangesAsTheRailAppearsShowsItsFirstCard() async throws {
        let row = Row(try section(["a", "b", "c", "d", "e", "f"]))
        let (window, rail) = try await show(row, settled: false)
        row.section = try section(["new", "a", "b", "c", "d", "e", "f"])
        try await settle(window)
        XCTAssertEqual(distance(rail, .leftToRight), 0, accuracy: 1)
    }

    /// The new list can be measured before the change is reported, when a
    /// rail one card along briefly shows the old first card again.
    func testARailOneCardAlongDoesNotJumpToANewFirstCard() async throws {
        let ids = ["a", "b", "c", "d", "e", "f", "g", "h"]
        let row = Row(try section(ids))
        let (window, rail) = try await show(row)
        let card = (rail.contentSize.width + HomeFeedMetrics.cardSpacing) / CGFloat(ids.count)
        rail.setContentOffset(CGPoint(x: card - rail.adjustedContentInset.left, y: 0), animated: false)
        try await settle(window)

        row.section = try section(["new"] + ids)
        try await settle(window)
        XCTAssertGreaterThan(distance(rail, .leftToRight), card / 2)
    }

    // MARK: - Which card is held

    private let before = ["a", "b", "c", "d"]
    private let added = ["new", "a", "b", "c", "d"]

    /// `isAtStart` nil is a rail that hasn't been measured.
    private func target(
        _ current: String?, isAtStart: Bool?, isMoving: Bool = false, _ ids: [String]
    ) -> String? {
        HomeFeedRow.scrollTarget(
            current: current, readings: isAtStart.map { [HomeFeedRow.StartReading(firstID: "a", isAtStart: $0)] } ?? [],
            isMoving: isMoving, oldIDs: before, ids: ids
        )
    }

    func testTheMeasuredStartDecides() {
        XCTAssertEqual(target("a", isAtStart: true, added), "new")
        XCTAssertEqual(target("c", isAtStart: true, added), "new", "iPad back at the start holds its middle card")
        XCTAssertEqual(target("c", isAtStart: false, added), "c", "a scrolled rail stays put")
        XCTAssertEqual(target("a", isAtStart: false, added), "a", "part way, with the first card still held")
        XCTAssertEqual(target("c", isAtStart: true, ["a", "new", "b", "c", "d"]), "c", "the first card is the same")
        XCTAssertEqual(target("c", isAtStart: false, ["a", "b", "d"]), "a", "a card that left goes to the start")
        XCTAssertNil(target("c", isAtStart: true, []))
    }

    func testAMovingRailIsNeverMoved() {
        for isAtStart in [true, false, nil] {
            XCTAssertEqual(target("a", isAtStart: isAtStart, isMoving: true, added), "a")
            XCTAssertEqual(target("c", isAtStart: isAtStart, isMoving: true, ["new", "a", "b"]), "c")
        }
    }

    func testARailNotMeasuredYetGoesByItsHeldCard() {
        XCTAssertEqual(target("a", isAtStart: nil, added), "new")
        XCTAssertEqual(target("c", isAtStart: nil, added), "c")
    }

    func testAReadingOfTheNewListDoesNotReplaceTheOldOne() {
        let old = HomeFeedRow.StartReading(firstID: "a", isAtStart: false)
        var readings = HomeFeedRow.adding(old, to: [])
        readings = HomeFeedRow.adding(.init(firstID: "new", isAtStart: true), to: readings)
        readings = HomeFeedRow.adding(.init(firstID: "new", isAtStart: false), to: readings)
        XCTAssertEqual(
            HomeFeedRow.scrollTarget(current: "b", readings: readings, isMoving: false, oldIDs: before, ids: added), "b")
        XCTAssertEqual(readings.count, 2)
    }
}
