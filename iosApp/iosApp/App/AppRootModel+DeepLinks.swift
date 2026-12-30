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
/// `vivid://search?q=<term>`, and on iPhone and iPad a shared title's
/// `https://vividapp.co/title/…` or `vivid://title/…`. A link that can't act
/// yet waits until someone is signed in with a profile. Any other host, such
/// as the widgets' `vivid://open`, only brings Vivid forward.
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
        // The web form of a shared title is handled, and queued, as Vivid's own.
        let url = SharedTitleLink(url: url)?.appURL ?? url
        if url.host?.lowercased() == "title" {
            // One tap can arrive twice, the second after the first has opened.
            if let last = lastSharedTitle, last.url == url, last.at.duration(to: .now) < .seconds(2) { return }
            lastSharedTitle = (url, .now)
        }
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
        // Never let it displace unrelated navigation waiting for the player. A
        // shared title still being looked up isn't waiting for one.
        if host == "availability", sharedTitleTap == nil,
           let pendingDeepLink, pendingDeepLink.host != "availability" { return }
        availabilityTap?.cancel()
        availabilityTap = nil
        if pendingDeepLink?.host == "availability" || host == "availability" {
            pendingDeepLink = nil
            pendingDeepLinkAccountID = nil
        }
        // Any newer link takes over from one still reading the downloads.
        if let downloadsTap {
            downloadsTap.cancel()
            self.downloadsTap = nil
            if pendingDeepLink?.host == "downloads" { pendingDeepLink = nil }
        }
        SharedTitleProblem.cancelWaiting()
        // Nor does one still looking up a shared title.
        if let sharedTitleTap {
            sharedTitleTap.cancel()
            self.sharedTitleTap = nil
            if pendingDeepLink?.host == "title" { pendingDeepLink = nil }
        }
        #endif
        // The same saved profile must still own a tap after selection.
        if returnLocked() || selectingAccount() {
            pendingDeepLink = url
            #if os(tvOS)
            // Spoken words belong to whoever is then chosen, not to the
            // profile used last.
            let isOwned = searchTerm == nil
            #else
            // A shared title was sent to the person, not to a profile.
            let isOwned = host != "title"
            #endif
            pendingDeepLinkAccountID = isOwned ? selectedAccount() : nil
            return
        }
        #if os(iOS)
        if host == "availability" {
            guard isAuthenticated, !isVideoOpen else {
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
                guard self.router.authState == .authenticated, !self.returnLocked(), !self.selectingAccount(), !self.isVideoOpen else { return }
                self.pendingDeepLink = nil
                self.pendingDeepLinkAccountID = nil
                guard let target,
                      originalAccount == nil || self.selectedAccount() == originalAccount else { return }
                switch target {
                case .item(let id):
                    self.router.front.navigate(to: .itemDetail(contentId: id))
                case .play(let id):
                    self.router.front.presentPlayerOrDownload(
                        contentId: id, prefersLastUsedVersion: true, viewerStart: viewerStart, copies: self.downloadedCopies)
                case .myRequests:
                    self.router.dismissItemDetail()
                    self.router.requestsMyRequests = true
                }
            }
            return
        }
        #endif

        if host == "downloads" {
            guard isAuthenticated else {
                pendingDeepLink = url
                pendingDeepLinkAccountID = selectedAccount()
                return
            }
            #if os(iOS)
            if !waitsForVideo(url) { openDownloads(url) }
            #endif
            return
        }

        #if os(iOS)
        if host == "title" {
            guard let link = SharedTitleLink(url: url) else { return }
            guard isAuthenticated else {
                pendingDeepLink = url
                return
            }
            if waitsForVideo(url) {
                pendingDeepLinkAccountID = nil
            } else {
                openSharedTitle(link)
            }
            return
        }
        #endif

        if let searchTerm {
            guard isAuthenticated else {
                pendingDeepLink = url
                return
            }
            #if os(iOS)
            // Search opens on the tab shell, under any cover. An item's
            // details close so Search shows.
            if waitsForVideo(url) { return }
            router.dismissTitles()
            #endif
            router.requestSearch(query: searchTerm)
            return
        }

        guard let contentId = Self.contentID(fromDeepLink: url) else { return }

        guard isAuthenticated else {
            pendingDeepLink = url
            // Another profile can be chosen before the first page shows.
            pendingDeepLinkAccountID = selectedAccount()
            return
        }

        switch host {
        case "item":
            #if os(iOS)
            if waitsForVideo(url) { return }
            router.front.navigate(to: .itemDetail(contentId: contentId))
            #else
            // Left open, a player would hide the title chosen in Top Shelf, or
            // start again on the way Back from it.
            router.closePlayer()
            router.navigate(to: .itemDetail(contentId: contentId))
            #endif
        case "play":
            #if os(iOS)
            if SeriesPlayLink.matches(url) {
                // As below: a page waiting for the player gives way to this.
                pendingDeepLink = nil
                playSeries(contentId, url: url, viewerStart: viewerStart)
                return
            }
            #endif
            let router = router
            #if os(iOS)
            // It takes the place of the app's own player. One playing over
            // Search isn't stopped for it.
            if router.front !== router, openPlayer.returningVideo?.isStillPlaying == true, waitsForVideo(url) { return }
            // A page still waiting for that player gives way to this too.
            pendingDeepLink = nil
            let copies = downloadedCopies
            #endif
            Task { @MainActor in
                #if os(iOS)
                // The iPhone and iPad player is a cover, not a page on the stack.
                router.front.presentPlayerOrDownload(
                    contentId: contentId, prefersLastUsedVersion: true, viewerStart: viewerStart, copies: copies)
                #else
                router.closePlayer()
                router.navigate(
                    to: .player(contentId: contentId, startFromBeginning: false, resumePosition: nil),
                    viewerStart: viewerStart)
                #endif
            }
        default:
            break
        }
    }

    #if os(iOS)
    /// A full-screen player is open, from the tabs, a title or Search.
    var isVideoOpen: Bool {
        router.presentedPlayer != nil || router.searchRouter?.presentedPlayer != nil || openPlayer.isOnScreen
    }

    private var openVideoID: UUID? {
        router.presentedPlayer?.id ?? router.searchRouter?.presentedPlayer?.id
    }

    /// Queues `url` until the open video closes, as nothing stops a video to
    /// show a page. It belongs to whoever is watching, so another profile
    /// chosen meanwhile drops it. False with no video open.
    private func waitsForVideo(_ url: URL) -> Bool {
        guard isVideoOpen else { return false }
        pendingDeepLink = url
        pendingDeepLinkAccountID = selectedAccount() ?? ""
        return true
    }

    /// Finds the episode a series' page would play, without opening the page.
    /// Tests replace it.
    static var nextEpisode: @MainActor (_ series: String) async -> String? = { series in
        guard let auth = await TokenStore.shared.captureOrdinaryRequestAuth() else { return nil }
        return await SeriesPlayEpisode.find(series: series, library: .live(auth))
    }

    /// Plays a series' next episode, or opens its page when there's none or
    /// it isn't known within ten seconds. A newer link takes over. A lock that
    /// comes first keeps the link waiting for the same viewer, and another
    /// viewer, or a video opened meanwhile, ends it.
    private func playSeries(_ series: String, url: URL, viewerStart: ViewerStartStamp?) {
        let account = selectedAccount()
        let (scope, wasOpen, video) = (VividCacheScope.current, isVideoOpen, openVideoID)
        let starts = router.playerStarts
        availabilityTap = Task { @MainActor [weak self] in
            let search = Task { await Self.nextEpisode(series) }
            let limit = Task {
                try? await Task.sleep(for: .seconds(10))
                search.cancel()
            }
            let episode = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            limit.cancel()
            guard let self, !Task.isCancelled else { return }
            self.availabilityTap = nil
            // One can also have been opened and closed again.
            guard self.selectedAccount() == account, VividCacheScope.current == scope, self.router.playerStarts == starts,
                  !self.isVideoOpen || (wasOpen && self.openVideoID == video) else { return }
            guard self.router.authState == .authenticated, !self.returnLocked(), !self.selectingAccount() else {
                guard self.pendingDeepLink == nil else { return }
                self.pendingDeepLink = url
                self.pendingDeepLinkAccountID = account
                self.pendingLinkStart = viewerStart
                return
            }
            let next = search.isCancelled ? nil : episode
            guard let link = next.map({ HomeWidgetLink.link("play", $0) }) ?? HomeWidgetLink.link("item", series) else { return }
            self.handleDeepLink(link, viewerStart: viewerStart)
        }
    }

    /// Opens the title's page once the active server has been searched for it.
    /// The link stays queued meanwhile, so a lock or a video that comes first
    /// keeps it waiting. Opening never plays anything.
    private func openSharedTitle(_ link: SharedTitleLink) {
        let url = link.appURL
        let account = selectedAccount()
        pendingDeepLink = url
        sharedTitleTap = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let answer = await self.resolveSharedTitle(link)
            guard !Task.isCancelled else { return }
            self.sharedTitleTap = nil
            guard self.pendingDeepLink == url, self.router.authState == .authenticated,
                  !self.returnLocked(), !self.selectingAccount(), !self.isVideoOpen else { return }
            // Another profile's library may answer differently.
            guard self.selectedAccount() == account else {
                self.openPendingDeepLink()
                return
            }
            self.pendingDeepLink = nil
            switch answer {
            case .item(let id):
                let front = self.router.front
                front.whereToWatchOffer = id
                front.navigate(to: .itemDetail(contentId: id))
            case .request(let type, let id):
                self.router.requestedPage = .requestDetail(mediaType: type, tmdbId: id)
            case .notInLibrary(let name):
                self.showSharedTitleProblem(.notInLibrary(name)) {}
            case .failed:
                self.showSharedTitleProblem(.failed) { [weak self] in self?.handleDeepLink(url, viewerStart: nil) }
            }
        }
    }

    /// Only a profile with downloads has the tab, which isn't known until its
    /// saved downloads are read, as just after launch. The link stays queued
    /// for the same viewer meanwhile, so a lock or a video that comes first
    /// keeps it waiting.
    private func openDownloads(_ url: URL) {
        let account = selectedAccount()
        pendingDeepLink = url
        pendingDeepLinkAccountID = account
        downloadsTap = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let hasDownloads = await self.loadDownloads()
            guard !Task.isCancelled else { return }
            self.downloadsTap = nil
            guard self.pendingDeepLink == url, self.router.authState == .authenticated,
                  !self.returnLocked(), !self.selectingAccount(), !self.isVideoOpen else { return }
            self.pendingDeepLink = nil
            guard hasDownloads, account == nil || self.selectedAccount() == account else { return }
            self.router.popToRoot()
            self.router.switchTab(to: .downloads)
        }
    }
    #endif

    /// `vivid://item/<id>`, with the ID escaped to stay one path segment.
    nonisolated static func itemLink(_ contentID: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        guard let segment = contentID.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "vivid://item/\(segment)")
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
        if let account, (selectedAccount() ?? "") != account { return }
        // Opened with the stamp of its arrival, not of this moment.
        handleDeepLink(url, viewerStart: viewerStart)
    }
}
