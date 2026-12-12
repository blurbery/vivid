// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(iOS)
import XCTest
@testable import Vivid

/// Which external-display scene the coordinator adopts as scenes connect and
/// disconnect (bridge spec 17.12). UIKit can't make an external scene in a
/// test, so stand-in scenes drive the tracker the coordinator uses.
final class ExternalDisplaySceneTrackerTests: XCTestCase {
    private final class Scene {}
    private typealias Tracker = VividExternalDisplay.SceneTracker<Scene>

    func testAttachAdoptsTheFirstExternalSceneOnce() {
        var tracker = Tracker()
        let first = Scene(), second = Scene()

        guard case .adopt(let adopted) = tracker.coreAttached(externalScenes: [first, second]) else {
            return XCTFail("The first attach adopts a connected external scene.")
        }
        XCTAssertTrue(adopted === first)
        XCTAssertTrue(tracker.adopted === first)

        // A later attach doesn't search again.
        guard case .none = tracker.coreAttached(externalScenes: [second, first]) else {
            return XCTFail("An adopted scene is kept across attaches.")
        }
        XCTAssertTrue(tracker.adopted === first)
    }

    func testAttachWithNoExternalSceneAdoptsNothing() {
        var tracker = Tracker()
        guard case .none = tracker.coreAttached(externalScenes: []) else {
            return XCTFail("There's nothing to adopt.")
        }
        XCTAssertNil(tracker.adopted)
    }

    func testASceneConnectingDuringPlaybackIsAdopted() {
        var tracker = Tracker()
        _ = tracker.coreAttached(externalScenes: [])
        let scene = Scene()

        guard case .adopt(let adopted) = tracker.sceneConnected(scene, isExternalDisplay: true, hasActiveCore: true) else {
            return XCTFail("A screen plugged in during playback takes the video.")
        }
        XCTAssertTrue(adopted === scene)
        XCTAssertTrue(tracker.adopted === scene)
    }

    func testConnectIgnoresOtherRolesAnIdlePlayerAndASecondScreen() {
        var tracker = Tracker()
        let application = Scene(), idle = Scene(), first = Scene(), second = Scene()

        guard case .none = tracker.sceneConnected(application, isExternalDisplay: false, hasActiveCore: true) else {
            return XCTFail("An application scene is never adopted.")
        }
        guard case .none = tracker.sceneConnected(idle, isExternalDisplay: true, hasActiveCore: false) else {
            return XCTFail("With no player open the screen keeps mirroring.")
        }
        XCTAssertNil(tracker.adopted)

        _ = tracker.sceneConnected(first, isExternalDisplay: true, hasActiveCore: true)
        guard case .none = tracker.sceneConnected(second, isExternalDisplay: true, hasActiveCore: true) else {
            return XCTFail("Only one scene is adopted at a time.")
        }
        XCTAssertTrue(tracker.adopted === first)
    }

    func testDisconnectingTheAdoptedSceneReleasesIt() {
        var tracker = Tracker()
        let scene = Scene()
        _ = tracker.coreAttached(externalScenes: [scene])

        guard case .release(let replacement) = tracker.sceneDisconnected(scene, remaining: [], hasActiveCore: true) else {
            return XCTFail("Unplugging the screen releases its scene.")
        }
        XCTAssertNil(replacement)
        XCTAssertNil(tracker.adopted)

        // With nothing adopted, a screen plugged back in is adopted again,
        // and so is one found by the next attach.
        let again = Scene()
        guard case .adopt = tracker.sceneConnected(again, isExternalDisplay: true, hasActiveCore: true) else {
            return XCTFail("Plugging a screen back in adopts it.")
        }
        XCTAssertTrue(tracker.adopted === again)
    }

    func testDisconnectReleasesEvenWithNoPlayerOpen() {
        var tracker = Tracker()
        let scene = Scene(), other = Scene()
        _ = tracker.coreAttached(externalScenes: [scene])

        // The player closed, then the screen was unplugged. Another external
        // scene isn't taken over until a player needs it.
        guard case .release(let replacement) = tracker.sceneDisconnected(
            scene, remaining: [other], hasActiveCore: false
        ) else {
            return XCTFail("The stale scene is released.")
        }
        XCTAssertNil(replacement)
        XCTAssertNil(tracker.adopted)

        guard case .adopt(let adopted) = tracker.coreAttached(externalScenes: [other]) else {
            return XCTFail("The next attach finds the remaining screen.")
        }
        XCTAssertTrue(adopted === other)
    }

    func testDisconnectMovesToAnotherConnectedScreenDuringPlayback() {
        var tracker = Tracker()
        let first = Scene(), second = Scene()
        _ = tracker.coreAttached(externalScenes: [first, second])

        // The system may still list the leaving scene; it is never its own
        // replacement.
        guard case .release(let replacement) = tracker.sceneDisconnected(
            first, remaining: [first, second], hasActiveCore: true
        ) else {
            return XCTFail("The adopted scene is released.")
        }
        XCTAssertTrue(replacement === second)
        XCTAssertTrue(tracker.adopted === second)
    }

    func testDisconnectingAnotherSceneChangesNothing() {
        var tracker = Tracker()
        let adopted = Scene(), other = Scene()
        _ = tracker.coreAttached(externalScenes: [adopted])

        guard case .none = tracker.sceneDisconnected(other, remaining: [adopted], hasActiveCore: true) else {
            return XCTFail("Only the adopted scene's disconnect matters.")
        }
        XCTAssertTrue(tracker.adopted === adopted)

        var empty = Tracker()
        guard case .none = empty.sceneDisconnected(other, remaining: [], hasActiveCore: true) else {
            return XCTFail("Nothing was adopted.")
        }
        XCTAssertNil(empty.adopted)
    }
}
#endif
