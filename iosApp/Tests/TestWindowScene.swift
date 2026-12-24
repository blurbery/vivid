import UIKit

/// The app's window scene, for tests that can't do without one. SwiftUI only
/// lays out a changed view, and focus only works, in a window on a scene.
@MainActor
enum TestWindowScene {
    /// The system launched the app without a scene, which it does now and
    /// then. Such a launch never gets one, so the tests have to be run again
    /// in a new launch.
    struct Missing: LocalizedError {
        let applicationState: UIApplication.State
        let sessions: Int

        var errorDescription: String? {
            "This launch of the app has no window scene (application state \(applicationState.rawValue), "
                + "\(sessions) scene sessions). Run the tests again in a new launch."
        }
    }

    private static var gaveUp = false

    /// Waits for the scene to connect, which can be after the first tests
    /// start. Once one test has waited in vain, the rest of the launch
    /// doesn't wait again.
    static func connected() async throws -> UIWindowScene {
        let deadline = ContinuousClock.now + .seconds(20)
        while true {
            if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first { return scene }
            guard !gaveUp, ContinuousClock.now < deadline else { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        gaveUp = true
        throw Missing(applicationState: UIApplication.shared.applicationState,
                      sessions: UIApplication.shared.openSessions.count)
    }
}
