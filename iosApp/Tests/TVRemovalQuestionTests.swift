#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// Removing on Jellyfin clears the title's place and Apple TV has no Undo,
/// so it asks first, and only there.
@MainActor
final class TVRemovalQuestionTests: XCTestCase {
    private func item(_ json: [String: Any]) throws -> SectionItem {
        try JSONDecoder().decode(SectionItem.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testOnlyJellyfinAsksAndNothingIsRemovedBeforeTheAnswer() throws {
        let film = try item(["contentId": "1", "type": "movie", "title": "Arrival", "positionSeconds": 60])
        let question = TVRemovalQuestion()
        var removals = 0
        for provider in [MediaServerProvider.silo, .emby] {
            question.removing(film, on: provider) { removals += 1 }
            XCTAssertNil(question.pending)
        }
        XCTAssertEqual(removals, 2)

        question.removing(film, on: .jellyfin) { removals += 1 }
        XCTAssertEqual(question.pending?.title, "Arrival")
        XCTAssertEqual(removals, 2)
        question.dismiss()
        XCTAssertNil(question.pending)
        XCTAssertEqual(removals, 2, "Cancel removes nothing")
    }

    func testAnEpisodeIsNamedWithItsSeries() throws {
        let name = TVRemovalQuestion.name(of: try item([
            "contentId": "1", "type": "episode", "title": "Pilot", "seriesTitle": "Severance", "seasonNumber": 1, "episodeNumber": 3,
        ]))
        XCTAssertTrue(name.hasPrefix("Severance \u{00B7} "), name)
        XCTAssertTrue(name.contains("3"), name)
    }

    private struct Page: View {
        let question: TVRemovalQuestion
        let focused: (Int?) -> Void
        @FocusState private var card: Int?

        var body: some View {
            HStack {
                ForEach(0..<3, id: \.self) { index in
                    Button("Card \(index)") {}.focused($card, equals: index)
                }
            }
            .defaultFocus($card, 1)
            .onChange(of: card, initial: true) { focused(card) }
            .modifier(TVRemovalQuestionAlert(question: question))
        }
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), what)
    }

    /// The real alert in a real window: Cancel has focus, and the card that
    /// asked has it again afterwards.
    func testCancelHasFocusAndTheCardGetsItBack() async throws {
        let scene = try await TestWindowScene.connected()
        let window = UIWindow(windowScene: scene)
        let question = TVRemovalQuestion()
        var card: Int?
        let previous = scene.keyWindow
        window.rootViewController = UIHostingController(rootView: Page(question: question) { card = $0 })
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previous?.makeKeyAndVisible()
        }
        try await wait("The middle card has focus") { card == 1 }

        let film = try item(["contentId": "1", "type": "movie", "title": "Arrival", "positionSeconds": 60])
        question.removing(film, on: .jellyfin) { XCTFail("Nobody pressed Remove") }
        try await wait("The alert is up") { window.rootViewController?.presentedViewController is UIAlertController }
        let alert = try XCTUnwrap(window.rootViewController?.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.actions.map(\.style), [.cancel, .destructive])
        XCTAssertTrue(alert.message?.contains("Arrival") == true, alert.message ?? "")
        try await wait("Focus is in the alert") {
            (UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView)?.isDescendant(of: alert.view) == true
        }
        let focusedView = try XCTUnwrap(UIFocusSystem.focusSystem(for: window)?.focusedItem as? UIView)
        XCTAssertEqual(Self.words(in: focusedView), "Cancel")

        question.dismiss()
        try await wait("The alert has gone") { window.rootViewController?.presentedViewController == nil }
        try await wait("The same card has focus again") { card == 1 }
    }

    private static func words(in view: UIView) -> String {
        if let label = view as? UILabel { return label.text ?? "" }
        let inside = view.subviews.map(words).filter { !$0.isEmpty }.joined(separator: " ")
        return inside.isEmpty ? view.accessibilityLabel ?? "" : inside
    }
}
#endif
