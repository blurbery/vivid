import AppIntents
import Foundation

/// Searches Vivid with what was asked. On Apple TV a short Siri press brings
/// up tvOS's dictation prompt, then runs this with the spoken words; on iPhone
/// and iPad Siri, Spotlight and the Shortcuts app run it. Vivid hands the
/// words to its own search link.
struct SearchVividIntent: ShowInAppSearchResultsIntent {
    static let title: LocalizedStringResource = "Search Vivid"
    static let description = IntentDescription("Opens Search in Vivid with what you asked for.")
    static let searchScopes: [StringSearchScope] = [.general, .movies, .tv]

    @Parameter(title: "Search Term", requestValueDialog: "What would you like to watch?")
    var criteria: StringSearchCriteria

    @MainActor
    func perform() async throws -> some IntentResult {
        if let url = IntentDeepLink.searchURL(for: criteria.term) {
            IntentDeepLink.deliver(url)
        }
        return .result()
    }
}

#if os(iOS)
/// What Resume Watching does in the app, for Siri, Spotlight, the Shortcuts
/// app and the Control Centre control alike.
///
/// It resumes the first title in Continue Watching, the one the Continue
/// Watching widget shows first. It follows the widgets' privacy rules: when
/// they hide the rows (a PIN, a signed-out profile, a launch that asks who's
/// watching, the time-away lock, or nothing saved yet), it opens Vivid
/// without playing anything.
///
/// It hands the link to the root view the way Search does, so the link waits
/// behind sign-in and the profile locks like any other. (`OpenURLIntent` only
/// opens universal links, which Vivid has none of.)
extension ResumeVividIntent {
    @MainActor
    static func resume() {
        if let url = link(snapshot: HomeWidgetStore.shared.load(), viewer: HomeScreenViewer.current()) {
            IntentDeepLink.deliver(url)
        }
    }

    /// The first Continue Watching title's link, or nil when the viewer can't
    /// be shown or there's nothing to resume, so Vivid only opens.
    static func link(
        snapshot: HomeWidgetSnapshot?,
        viewer: Result<HomeScreenViewer, TopShelfAccess.Refusal>
    ) -> URL? {
        guard case .success(let current) = viewer, let snapshot, snapshot.owner == current.widgetOwner,
              let first = snapshot.continueWatching.first
        else { return nil }
        return HomeWidgetLink.url(for: first)
    }
}

/// The phrases Siri and Spotlight offer without any setup. Phrases are a
/// published contract once shipped: add new ones, don't reword these.
struct VividAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ResumeVividIntent(),
            phrases: [
                "Resume in \(.applicationName)",
                "Continue watching in \(.applicationName)",
            ],
            shortTitle: "Resume Watching",
            systemImageName: "play.circle"
        )
        AppShortcut(
            intent: SearchVividIntent(),
            phrases: [
                "Search \(.applicationName)",
            ],
            shortTitle: "Search",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: PlayTitleIntent(),
            phrases: [
                "Play \(\.$target) in \(.applicationName)",
                "Play something in \(.applicationName)",
            ],
            shortTitle: "Play a Title",
            systemImageName: "play.rectangle"
        )
    }
}
#endif

/// The `vivid://` links Siri and App Shortcuts hand to the app, and the one
/// waiting from a cold launch. The root view queues a link like any other
/// until someone is signed in with a profile.
@MainActor
enum IntentDeepLink {
    /// The system can run an intent on a cold launch before the root view is
    /// listening; the root view takes this when it first appears.
    private static var pendingURL: URL?

    static func deliver(_ url: URL) {
        pendingURL = url
        NotificationCenter.default.post(name: .vividDeepLink, object: nil, userInfo: ["url": url])
    }

    static func consumePending() -> URL? {
        defer { pendingURL = nil }
        return pendingURL
    }

    static func clearPending(matching url: URL) {
        if pendingURL?.absoluteString == url.absoluteString { pendingURL = nil }
    }

    /// The trimmed term of a search link, empty when it has none; nil for
    /// any other link.
    nonisolated static func term(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "vivid", url.host?.lowercased() == "search",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let value = components.queryItems?.first { $0.name == "q" }?.value ?? ""
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `vivid://search?q=<term>`.
    nonisolated static func searchURL(for term: String) -> URL? {
        var components = URLComponents()
        components.scheme = "vivid"
        components.host = "search"
        components.queryItems = [URLQueryItem(name: "q", value: term)]
        return components.url
    }
}
