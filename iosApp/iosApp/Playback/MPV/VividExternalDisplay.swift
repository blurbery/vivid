// SPDX-License-Identifier: GPL-3.0-only
// Additional permission: LICENSE-APPLE-EXCEPTION at the repository root.
#if os(iOS)
import UIKit

/// Shows Lucid's video on an external screen when iOS gives Vivid an
/// external-display scene. One per process, main actor only. It looks for
/// such a scene when a core attaches, and while a core is attached it follows
/// scenes connecting and disconnecting, so a screen plugged in during
/// playback takes the video and an unplugged one gives it back to the device
/// (bridge spec 17.12).
///
/// `@preconcurrency` for the same reason as `VividPlayerVideoSurface`: the
/// core's calls stay plain synchronous calls, reported as warnings in
/// Swift 5 mode, because the bridge spec keeps the core nonisolated.
@preconcurrency @MainActor
final class VividExternalDisplay {
    /// `nonisolated` so `VividPlayerCore`, which isn't main-actor isolated
    /// (bridge spec 4.2), can reach it. It's a constant reference to a
    /// main-actor type, so it's safe to share.
    nonisolated static let shared = VividExternalDisplay()

    /// Which external scene is adopted, and what a scene connecting or
    /// disconnecting changes. It holds no UIKit state of its own, so tests
    /// drive it with stand-in scenes.
    struct SceneTracker<Scene: AnyObject> {
        enum Change {
            /// Nothing to do, and no placement refresh.
            case none
            /// Adopt this scene: give it the external window.
            case adopt(Scene)
            /// The adopted scene has gone: release its window, then adopt
            /// `replacement` when another external scene is still connected.
            case release(replacement: Scene?)
        }

        private(set) var adopted: Scene?

        /// A core attached. Looks for a scene only when none is adopted.
        mutating func coreAttached(externalScenes: [Scene]) -> Change {
            guard adopted == nil, let scene = externalScenes.first else { return .none }
            adopted = scene
            return .adopt(scene)
        }

        /// A scene connected. Only an external-display scene is adopted, only
        /// when none is adopted already, and only while a core is attached: a
        /// screen connected with no player open keeps mirroring the device,
        /// and the next attach finds it.
        mutating func sceneConnected(_ scene: Scene, isExternalDisplay: Bool, hasActiveCore: Bool) -> Change {
            guard isExternalDisplay, hasActiveCore, adopted == nil else { return .none }
            adopted = scene
            return .adopt(scene)
        }

        /// A scene disconnected. Only the adopted scene matters. `remaining`
        /// is the external-display scenes still connected.
        mutating func sceneDisconnected(_ scene: Scene, remaining: [Scene], hasActiveCore: Bool) -> Change {
            guard let current = adopted, current === scene else { return .none }
            let replacement = hasActiveCore ? remaining.first(where: { $0 !== scene }) : nil
            adopted = replacement
            return .release(replacement: replacement)
        }
    }

    private weak var activeCore: VividPlayerCore?
    private var tracker = SceneTracker<UIWindowScene>()
    private var window: UIWindow?
    private var rootController: UIViewController?
    private var sceneObservers: [NSObjectProtocol] = []

    private nonisolated init() {}

    /// Only the role counts, never the screen: an iPad window dragged to an
    /// extended display is an application scene. Pure, so callable from any
    /// isolation (bridge spec 9.1).
    nonisolated static func isExternalDisplayRole(_ role: UISceneSession.Role) -> Bool {
        role.rawValue == "UIWindowSceneSessionRoleExternalDisplay"
            || role.rawValue == "UIWindowSceneSessionRoleExternalDisplayNonInteractive"
    }

    /// Where video goes on the external screen, while a scene is adopted.
    var externalRootView: UIView? { tracker.adopted == nil ? nil : rootController?.view }

    /// Makes `core` the one whose video may go external, replacing any other.
    func attach(_ core: VividPlayerCore) {
        activeCore = core
        observeScenesIfNeeded()
        apply(tracker.coreAttached(externalScenes: connectedExternalScenes()))
        activeCore?.externalDisplayDidChange()
    }

    func detach(_ core: VividPlayerCore) {
        if activeCore === core { activeCore = nil }
    }

    // MARK: Scene lifecycle

    /// Registered once, on the first attach. Both notifications are observed
    /// on the main queue, whichever thread posts them.
    private func observeScenesIfNeeded() {
        guard sceneObservers.isEmpty else { return }
        let center = NotificationCenter.default
        sceneObservers = [
            center.addObserver(forName: UIScene.willConnectNotification, object: nil, queue: .main) { [weak self] note in
                let scene = SceneReference(note.object as? UIWindowScene)
                MainActor.assumeIsolated { self?.sceneWillConnect(scene.value) }
            },
            center.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] note in
                let scene = SceneReference(note.object as? UIWindowScene)
                MainActor.assumeIsolated { self?.sceneDidDisconnect(scene.value) }
            },
        ]
    }

    /// Carries the notification's scene into the main-actor call. The
    /// observers run on the main queue, where the scene is safe to use.
    private struct SceneReference: @unchecked Sendable {
        let value: UIWindowScene?
        init(_ value: UIWindowScene?) { self.value = value }
    }

    private func sceneWillConnect(_ scene: UIWindowScene?) {
        guard let scene else { return }
        apply(tracker.sceneConnected(
            scene,
            isExternalDisplay: Self.isExternalDisplayRole(scene.session.role),
            hasActiveCore: activeCore != nil
        ))
    }

    private func sceneDidDisconnect(_ scene: UIWindowScene?) {
        guard let scene else { return }
        apply(tracker.sceneDisconnected(
            scene,
            remaining: connectedExternalScenes(),
            hasActiveCore: activeCore != nil
        ))
    }

    private func connectedExternalScenes() -> [UIWindowScene] {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { Self.isExternalDisplayRole($0.session.role) }
    }

    /// Carries out a tracker change. Every adoption and release ends with the
    /// active core's placement refresh, which moves the video to the external
    /// screen or back to the device.
    private func apply(_ change: SceneTracker<UIWindowScene>.Change) {
        switch change {
        case .none:
            return
        case .adopt(let scene):
            showWindow(on: scene)
        case .release(let replacement):
            releaseWindow()
            if let replacement { showWindow(on: replacement) }
        }
        activeCore?.externalDisplayDidChange()
    }

    private func showWindow(on scene: UIWindowScene) {
        if let window, window.windowScene !== scene {
            releaseWindow()
        }
        if window == nil {
            let controller = UIViewController()
            controller.view.backgroundColor = .black
            controller.view.frame = scene.coordinateSpace.bounds
            let window = UIWindow(windowScene: scene)
            window.backgroundColor = .black
            window.rootViewController = controller
            window.isHidden = false
            self.window = window
            rootController = controller
        }
    }

    /// Hides and lets go of the external window and its root view controller.
    /// The core's container is moved out by the placement refresh that
    /// follows, not here.
    private func releaseWindow() {
        window?.isHidden = true
        window?.rootViewController = nil
        // Takes the window off its scene now, not whenever it's freed.
        window?.windowScene = nil
        window = nil
        rootController = nil
    }
}
#endif
