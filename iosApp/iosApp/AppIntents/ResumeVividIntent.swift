#if os(iOS)
import AppIntents

/// Opens Vivid and resumes the first title in Continue Watching: the Resume
/// Watching App Shortcut, and the Control Centre and Lock Screen control.
///
/// Both the app and the widget extension compile this file, because iOS only
/// lets a control open the app when the intent belongs to both.
/// `openAppWhenRun` has the system run it in the app, in the foreground, so
/// choosing the title and checking who may see it are in the app's
/// `resume()` (`SearchVividIntent.swift`). The extension's does nothing.
/// `openAppWhenRun` is deprecated from iOS 26 in favour of `supportedModes`,
/// which iOS 18 doesn't have.
struct ResumeVividIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Watching"
    static let description = IntentDescription("Plays the first title in Continue Watching in Vivid.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Self.resume()
        return .result()
    }
}
#endif
