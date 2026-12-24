#if os(tvOS)
import SwiftUI
import XCTest
@testable import VividTV

/// The player's press view, which hears the remote while the controls are
/// hidden, has to end up with focus however late the picture comes.
@MainActor
final class TVPressCaptureFocusTests: XCTestCase {
    @Observable
    final class Stage {
        var playerIsOpen = false
        var hasPicture = false
        var hasOtherControl = false
    }

    private struct Page: View {
        @Bindable var stage: Stage

        var body: some View {
            Button("Play") {}
                .fullScreenCover(isPresented: $stage.playerIsOpen) {
                    ZStack {
                        Color.black
                        if stage.hasPicture { TVPressCaptureView() }
                        if stage.hasOtherControl { Button("Other") {} }
                    }
                }
        }
    }

    private func open(_ stage: Stage) async throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for _ in 0..<100 where scene.activationState != .foregroundActive { try await Task.sleep(for: .milliseconds(50)) }
        try XCTSkipUnless(scene.activationState == .foregroundActive, "Focus needs the app on screen")
        let before = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Page(stage: stage))
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
            before?.makeKeyAndVisible()
        }
        return window
    }

    private func focus(in window: UIWindow) -> UIFocusItem? {
        UIFocusSystem.focusSystem(for: window)?.focusedItem
    }

    private func pressView(in view: UIView) -> UIView? {
        view is TVRemotePressSinkView ? view : view.subviews.lazy.compactMap { self.pressView(in: $0) }.first
    }

    private func wait(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(condition(), what)
    }

    func testAPictureThatComesLateStillHearsTheRemote() async throws {
        let stage = Stage()
        let window = try await open(stage)
        try await wait("the page has focus") { focus(in: window) != nil }
        stage.playerIsOpen = true
        try await wait("nothing has focus while the player loads") { focus(in: window) == nil }
        // Past the time in which the focus engine is still looking.
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(focus(in: window))

        stage.hasPicture = true
        try await wait("the press view has focus") { focus(in: window) is TVRemotePressSinkView }
    }

    func testThePressViewLeavesFocusWhereItIs() async throws {
        let stage = Stage()
        let window = try await open(stage)
        stage.hasOtherControl = true
        stage.playerIsOpen = true
        try await wait("the player is open") {
            window.rootViewController?.presentedViewController?.transitionCoordinator == nil
                && window.rootViewController?.presentedViewController?.view.window != nil
        }
        // The page's own button can hold focus until the player has opened.
        try await Task.sleep(for: .seconds(2))
        let held = try XCTUnwrap(focus(in: window))

        stage.hasPicture = true
        let player = try XCTUnwrap(window.rootViewController?.presentedViewController?.view)
        try await wait("the press view is laid out") { pressView(in: player)?.bounds.isEmpty == false }
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(focus(in: window) === held)
    }
}
#endif
