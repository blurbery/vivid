import SwiftUI
import XCTest
@testable import Vivid

/// Home opens where its tab was left, from the first frame, and only for the
/// viewer who left it there.
@MainActor
final class HomeScrollPlaceTests: XCTestCase {
    override func tearDown() async throws {
        HomeScrollPlace.shared.forget()
        try await super.tearDown()
    }

    func testAnotherViewerStartsAtTheTop() {
        let place = HomeScrollPlace()
        place.keep(900, for: "first")
        XCTAssertEqual(place.offset(for: "first"), 900)
        XCTAssertEqual(place.offset(for: "second"), 0)
        XCTAssertEqual(place.offset(for: "first"), 0, "Gone for good after a switch")
        place.keep(900, for: nil)
        XCTAssertEqual(place.offset(for: nil), 0)
    }

    /// Home's own shape: a tall Spotlight that isn't lazy, then lazy rows of
    /// different heights, under the top edge.
    private struct Page: View {
        static let spotlight: CGFloat = 560
        static let gap: CGFloat = 30
        static func height(_ row: Int) -> CGFloat { row < 2 ? 214 : row.isMultiple(of: 2) ? 262 : 246 }
        static func top(_ row: Int) -> CGFloat {
            spotlight + gap + (0..<row).reduce(0) { $0 + height($1) + gap }
        }

        let viewer: String
        let log: Log
        @State private var refresh = PageRefreshState.idle

        var body: some View {
            GeometryReader { _ in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: Self.gap) {
                        Color.red.frame(height: Self.spotlight)
                        HomeRowStack(viewer: viewer, spacing: Self.gap) {
                            ForEach(0..<12, id: \.self) { row in
                                Color.blue.frame(height: Self.height(row))
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { log.rows[row] = $0 }
                            }
                        }
                    }
                    .padding(.bottom, 96)
                }
                .modifier(KeepsHomeScrollPlace(viewer: viewer))
                .modifier(PagePullToRefresh(state: $refresh))
                .ignoresSafeArea(.container, edges: .top)
            }
        }
    }

    @MainActor private final class Log { var rows: [Int: CGFloat] = [:] }

    private func scrollView(in view: UIView) -> UIScrollView? {
        if let scroll = view as? UIScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    func testReturningShowsTheSameRowsFromTheFirstFrame() async throws {
        let scene = try await TestWindowScene.connected()
        for place in [CGFloat(180), 900, 1_730, 2_400] {
            HomeScrollPlace.shared.keep(place, for: "me")
            let log = Log()
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.rootViewController = UIHostingController(rootView: Page(viewer: "me", log: log))
            window.isHidden = false
            window.layoutIfNeeded()
            let scroll = try XCTUnwrap(scrollView(in: window))
            var offsets = [scroll.contentOffset.y]
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(16))
                offsets.append(scroll.contentOffset.y)
            }
            XCTAssertEqual(Set(offsets.map { $0.rounded() }), [place], "Moved after it was shown: \(offsets)")
            let seen = log.rows.filter { $0.value > -250 && $0.value < 874 }
            XCTAssertFalse(seen.isEmpty)
            for (row, y) in seen {
                XCTAssertEqual(y, Page.top(row) - place, accuracy: 1, "Row \(row) at \(place)")
            }
            XCTAssertEqual(HomeScrollPlace.shared.offset(for: "me"), place, accuracy: 1)
            window.isHidden = true
        }
    }

    func testANewVisitStartsAtTheTop() async throws {
        let scene = try await TestWindowScene.connected()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: Page(viewer: "me", log: Log()))
        window.isHidden = false
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(try XCTUnwrap(scrollView(in: window)).contentOffset.y, 0, accuracy: 0.5)
        window.isHidden = true
    }
}
