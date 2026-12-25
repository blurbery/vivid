import Foundation

extension Notification.Name {
    /// A `vivid://` link to open, under the user-info key `"url"`.
    static let vividDeepLink = Notification.Name("vividDeepLink")
    /// A saved profile was chosen and Home rebuilt for it.
    static let vividSavedProfileChosen = Notification.Name("vividSavedProfileChosen")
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

    /// Acts on a link that arrived now.
    func handleDeepLink(_ url: URL) {
        let stamp: ViewerStartStamp?
        #if os(iOS)
        let mayPlay = url.host?.lowercased() == "play" || RequestAlert.asksToPlay(url)
        #else
        let mayPlay = url.host?.lowercased() == "play"
        #endif
        if url.scheme?.lowercased() == "vivid", mayPlay,
           Self.contentID(fromDeepLink: url) != nil {
            stamp = VividPlaybackHold.shared.waitingStart(isExternalLink: true)
        } else {
            stamp = nil
        }
        handleDeepLink(url, viewerStart: stamp)
    }

    /// `viewerStart` is when the link arrived: now, or earlier for one that
    /// waited. Only `vivid://play` and an alert's Play button use it, as the
    /// start of their playback.
    private func handleDeepLink(_ url: URL, viewerStart: ViewerStartStamp?) {
        // Whatever this call leaves waiting keeps its arrival; the rest go.
        defer { if pendingDeepLink == url { pendingLinkStart = viewerStart } }
        guard url.scheme?.lowercased() == "vivid", let host = url.host?.lowercased() else { return }

        // Acting on a search link stops playback and resets the screens on
        // Apple TV, so one without words must do nothing at all.
        let searchTerm = IntentDeepLink.term(from: url)
        if searchTerm?.isEmpty == true { return }

        let isAuthenticated = router.authState == .authenticated
        #if os(iOS)
        // A private link is unverified until the resolver checks its route.
        // Never let it displace unrelated navigation waiting for the player.
        if host == "availability", let pendingDeepLink, pendingDeepLink.host != "availability" { return }
        availabilityTap?.cancel()
        availabilityTap = nil
        if pendingDeepLink?.host == "availability" || host == "availability" {
            pendingDeepLink = nil
            pendingDeepLinkAccountID = nil
        }
        // The same saved profile must still own a tap after selection.
        if returnLocked() || selectingAccount() {
            pendingDeepLink = url
            pendingDeepLinkAccountID = selectingAccount() ? selectedAccount() : nil
            return
        }
        if host == "availability" {
            guard isAuthenticated, router.presentedPlayer == nil else {
                pendingDeepLink = url
                pendingDeepLinkAccountID = selectedAccount()
                return
            }
            let originalAccount = selectedAccount()
            pendingDeepLink = url
            pendingDeepLinkAccountID = originalAccount
            availabilityTap = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled else { return }
                let target = await self.resolveAvailability(url)
                guard !Task.isCancelled, self.pendingDeepLink == url else { return }
                // Leave the original link queued for the same viewer on unlock.
                guard self.router.authState == .authenticated, !self.returnLocked(), !self.selectingAccount(), self.router.presentedPlayer == nil else { return }
                self.pendingDeepLink = nil
                self.pendingDeepLinkAccountID = nil
                guard let target,
                      originalAccount == nil || self.selectedAccount() == originalAccount else { return }
                switch target {
                case .item(let id):
                    self.router.navigate(to: .itemDetail(contentId: id))
                case .play(let id):
                    self.router.presentPlayerOrDownload(
                        contentId: id, prefersLastUsedVersion: true, viewerStart: viewerStart, copies: self.downloadedCopies)
                case .myRequests:
                    self.router.dismissItemDetail()
                    self.router.requestsMyRequests = true
                }
            }
            return
        }
        #else
        if ProfileLaunchPreferences.shared.requiresSelectionAfterBackground() {
            pendingDeepLink = url
            pendingDeepLinkAccountID = nil
            return
        }
        #endif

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
            #if os(iOS)
            // Search opens on the tab shell, under any cover. A playing video
            // isn't stopped for it: the search waits until the player closes.
            // It belongs to whoever is watching, so another profile chosen
            // meanwhile drops it. An item's details close so Search shows.
            if router.presentedPlayer != nil {
                pendingDeepLink = url
                pendingDeepLinkAccountID = selectedAccount() ?? ""
                return
            }
            router.dismissItemDetail()
            #endif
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
            #if os(iOS)
            let copies = downloadedCopies
            #endif
            Task { @MainActor in
                #if os(iOS)
                // The iPhone and iPad player is a cover, not a page on the stack.
                router.presentPlayerOrDownload(
                    contentId: contentId, prefersLastUsedVersion: true, viewerStart: viewerStart, copies: copies)
                #else
                router.navigate(
                    to: .player(contentId: contentId, startFromBeginning: false, resumePosition: nil),
                    viewerStart: viewerStart)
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

    /// Opens the queued link once someone is signed in with a profile. A link
    /// queued behind the saved-profile picker or a player is dropped when
    /// another profile was chosen.
    func openPendingDeepLink() {
        guard let url = pendingDeepLink else { return }
        let viewerStart = pendingLinkStart
        let account = pendingDeepLinkAccountID
        pendingDeepLink = nil
        pendingDeepLinkAccountID = nil
        #if os(iOS)
        if let account, (selectedAccount() ?? "") != account { return }
        #else
        if let account, TVSavedAccountStore.shared.activeAccount?.id != account { return }
        #endif
        // Opened with the stamp of its arrival, not of this moment.
        handleDeepLink(url, viewerStart: viewerStart)
    }
}
