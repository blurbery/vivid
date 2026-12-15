import Foundation

extension Notification.Name {
    /// A `vivid://` link to open, under the user-info key `"url"`.
    static let vividDeepLink = Notification.Name("vividDeepLink")
}

/// A recovered session asks for a profile only when nobody holds one.
func shouldPresentProfileSelectionAfterRecovery(isLoggedIn: Bool, activeProfileID: String?) -> Bool {
    isLoggedIn && activeProfileID == nil
}

/// `vivid://item/<id>`, `vivid://play/<id>`, `vivid://downloads` and
/// `vivid://search?q=<term>`. A link that can't act yet waits until someone
/// is signed in with a profile. Any other host, such as the widgets'
/// `vivid://open`, only brings Vivid forward.
extension AppRootModel {
    func receiveDeepLink(_ notification: Notification) {
        guard let url = notification.userInfo?["url"] as? URL else { return }
        #if os(iOS)
        NotificationDeepLinkCoordinator.shared.clearPendingURL(matching: url)
        #endif
        IntentDeepLink.clearPending(matching: url)
        handleDeepLink(url)
    }

    func handleDeepLink(_ url: URL) {
        guard url.scheme?.lowercased() == "vivid", let host = url.host?.lowercased() else { return }

        // Acting on a search link stops playback and resets the screens on
        // Apple TV, so one without words must do nothing at all.
        let searchTerm = IntentDeepLink.term(from: url)
        if searchTerm?.isEmpty == true { return }

        // During the profile return lock a link must not open the previous
        // profile's data, even briefly.
        if ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() {
            pendingDeepLink = url
            return
        }

        let isAuthenticated = router.authState == .authenticated

        if host == "downloads" {
            guard isAuthenticated else {
                pendingDeepLink = url
                return
            }
            #if os(iOS)
            guard DownloadManager.shared.downloadsEnabled else { return }
            router.popToRoot()
            router.switchTab(to: .downloads)
            #endif
            return
        }

        if let searchTerm {
            guard isAuthenticated else {
                pendingDeepLink = url
                return
            }
            router.requestSearch(query: searchTerm)
            return
        }

        guard let contentId = Self.contentID(fromDeepLink: url) else { return }

        guard isAuthenticated else {
            pendingDeepLink = url
            return
        }

        switch host {
        case "item":
            router.navigate(to: .itemDetail(contentId: contentId))
        case "play":
            let router = router
            Task { @MainActor in
                #if os(iOS)
                // The iPhone and iPad player is a cover, not a page on the stack.
                router.presentPlayer(contentId: contentId, prefersLastUsedVersion: true)
                #else
                router.navigate(to: .player(contentId: contentId, startFromBeginning: false, resumePosition: nil))
                #endif
            }
        default:
            break
        }
    }

    /// The item ID in `vivid://<action>/<id>`. The ID is one escaped path
    /// segment, so it's read before unescaping: an ID holding `/` stays whole.
    nonisolated static func contentID(fromDeepLink url: URL) -> String? {
        let segments = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: true)
        guard let first = segments.first,
              let id = String(first).removingPercentEncoding?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty
        else { return nil }
        return id
    }
}
