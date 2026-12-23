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
        var body: some View { HomeFeedRow(section: row.section) }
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

    private func show(_ row: Row) async throws -> (window: UIWindow, rail: UIScrollView) {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.windowScene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        window.rootViewController = UIHostingController(
            rootView: Host(row: row).environment(AppRouter()).environmentObject(OverlayPrefsStore())
        )
        window.isHidden = false
        addTeardownBlock { @MainActor in
            window.isHidden = true
            window.rootViewController = nil
        }
        try await settle(window)
        return (window, try XCTUnwrap(rail(in: window)))
    }

    func testARailAtItsStartShowsANewFirstCard() async throws {
        let row = Row(try section(["a", "b", "c", "d", "e", "f"]))
        let (window, rail) = try await show(row)
        let start = -rail.adjustedContentInset.left
        XCTAssertEqual(rail.contentOffset.x, start, accuracy: 1)

        row.section = try section(["new", "a", "b", "c", "d", "e", "f"])
        try await settle(window)
        XCTAssertEqual(rail.contentOffset.x, start, accuracy: 1, "the new card must not sit off screen")

        // The last title moving to the front is the same case.
        row.section = try section(["f", "new", "a", "b", "c", "d", "e"])
        try await settle(window)
        XCTAssertEqual(rail.contentOffset.x, start, accuracy: 1)
    }

    func testOnlyARailAtItsStartTakesTheNewFirstCard() {
        func target(_ current: String?, atStart: Bool, _ ids: [String]) -> String? {
            HomeFeedRow.scrollTarget(current: current, isAtStart: atStart, oldIDs: ["a", "b", "c", "d"], ids: ids)
        }
        let added = ["new", "a", "b", "c", "d"]
        XCTAssertEqual(target("a", atStart: true, added), "new")
        XCTAssertEqual(target("c", atStart: true, added), "new", "iPad back at the start holds its middle card")
        XCTAssertEqual(target("c", atStart: false, added), "c", "a scrolled rail stays put")
        XCTAssertEqual(target("c", atStart: true, ["a", "new", "b", "c", "d"]), "c", "the first card is the same")
        XCTAssertEqual(target("c", atStart: false, ["a", "b", "d"]), "a", "a card that left goes to the start, as before")
        XCTAssertNil(target("c", atStart: true, []))
    }
}
