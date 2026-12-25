#if os(iOS)
import AppIntents
import SwiftUI
import WidgetKit

/// The Resume Watching button for Control Centre, the Lock Screen and the
/// Action button. It runs the same intent as the App Shortcut, in the app,
/// and reads nothing itself, so it never shows what would play.
struct ResumeControl: ControlWidget {
    /// Added controls are saved under this kind, so it never changes.
    private static let kind = "com.blurbery.vivid.control.resume"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: ResumeVividIntent()) {
                Label("Resume Watching", systemImage: "play.circle")
            }
        }
        .displayName("Resume Watching")
        .description("Pick up where you left off in Vivid.")
    }
}

extension ResumeVividIntent {
    /// The app resumes. The extension can't read the Keychain to check for a
    /// PIN, so it never picks a title.
    @MainActor
    static func resume() {}
}
#endif
