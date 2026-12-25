import XCTest
#if os(tvOS)
@testable import VividTV
#else
@testable import Vivid
#endif

/// Where a `vivid://` link lands: behind Who's watching it waits for the same
/// profile, and otherwise it opens in front of whatever covers the screen.
@MainActor
final class LinksOpenRightTests: XCTestCase {
    // MARK: Behind Who's watching

    func testATitleWaitsForTheSameProfile() async throws {
        for link in ["vivid://item/movie", "vivid://play/movie"] {
            for (chosen, opens) in [("owner", true), ("other", false)] {
                let model = makeModel()
                let url = try XCTUnwrap(URL(string: link))
                model.selectingAccount = { true }
                model.handleDeepLink(url)
                model.openPendingDeepLink()
                try await settle()
                XCTAssertEqual(model.pendingDeepLink, url)
                XCTAssertFalse(hasOpenedATitle(model))

                model.selectingAccount = { false }
                model.selectedAccount = { chosen }
                model.openPendingDeepLink()
                try await settle()
                XCTAssertNil(model.pendingDeepLink)
                XCTAssertEqual(hasOpenedATitle(model), opens, "\(link) for \(chosen)")
            }
        }
    }

    /// A link can arrive while Vivid is still starting, before the picker is
    /// up, and another profile can then be chosen.
    func testATitleThatArrivesDuringLaunchKeepsItsProfile() async throws {
        for link in ["vivid://item/movie", "vivid://play/movie"] {
            for (chosen, opens) in [("owner", true), ("other", false)] {
                let model = makeModel()
                model.router.authState = .needsProfile
                model.handleDeepLink(try XCTUnwrap(URL(string: link)))
                XCTAssertNotNil(model.pendingDeepLink)

                model.selectedAccount = { chosen }
                model.router.authState = .authenticated
                model.openPendingDeepLink()
                try await settle()
                XCTAssertEqual(hasOpenedATitle(model), opens, "\(link) for \(chosen)")
            }
        }
    }

    func testAnItemLinkKeepsItsID() throws {
        for id in ["movie", "tv/1 2", "série?x#y"] {
            XCTAssertEqual(AppRootModel.contentID(fromDeepLink: try XCTUnwrap(AppRootModel.itemLink(id))), id)
        }
    }

    #if os(tvOS)
    /// The words belong to whoever said them, not to the profile used last.
    func testASpokenSearchWaitsForAnyProfile() throws {
        let model = makeModel()
        model.selectingAccount = { true }
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://search?q=film")))
        XCTAssertNil(model.router.requestedSearch)

        model.selectingAccount = { false }
        model.selectedAccount = { "other" }
        model.openPendingDeepLink()
        XCTAssertEqual(model.router.requestedSearch?.query, "film")
    }

    func testATopShelfTitleIsNotLeftUnderAnOpenPlayer() async throws {
        for link in ["vivid://item/movie", "vivid://play/movie"] {
            let model = makeModel()
            model.router.presentPlayer(contentId: "left open")
            model.handleDeepLink(try XCTUnwrap(URL(string: link)))
            try await settle()
            XCTAssertNil(model.router.presentedPlayer)
            XCTAssertEqual(model.router.path.count, 1)
        }
    }

    /// Play on a title's page puts the player on the stack.
    func testATopShelfTitleReplacesAPlayerOnTheStack() async throws {
        for link in ["vivid://item/movie", "vivid://play/movie"] {
            let model = makeModel()
            model.router.navigate(to: .itemDetail(contentId: "page"))
            model.router.navigate(to: .player(contentId: "left open", startFromBeginning: false, resumePosition: nil))
            model.handleDeepLink(try XCTUnwrap(URL(string: link)))
            try await settle()
            XCTAssertEqual(model.router.path.count, 2, "The title's page stays underneath")
            XCTAssertEqual(model.router.isPlayerOpen, link.hasPrefix("vivid://play"))
        }
    }
    #endif

    #if os(iOS)
    // MARK: Downloads

    func testDownloadsWaitsForTheSavedDownloadsToBeRead() async throws {
        let url = try XCTUnwrap(URL(string: "vivid://downloads"))
        for hasDownloads in [true, false] {
            let model = makeModel()
            model.loadDownloads = {
                await Task.yield()
                return hasDownloads
            }
            model.handleDeepLink(url)
            XCTAssertNil(model.router.requestedTab)
            await model.downloadsTap?.value
            XCTAssertEqual(model.router.requestedTab, hasDownloads ? .downloads : nil)
            XCTAssertNil(model.pendingDeepLink)
        }
    }

    func testDownloadsReadDuringALockOrASwitchOpensNothing() async throws {
        let url = try XCTUnwrap(URL(string: "vivid://downloads"))
        let locked = makeModel()
        locked.loadDownloads = { [weak locked] in
            locked?.selectingAccount = { true }
            return true
        }
        locked.handleDeepLink(url)
        await locked.downloadsTap?.value
        XCTAssertNil(locked.router.requestedTab)
        XCTAssertEqual(locked.pendingDeepLink, url, "kept for the same viewer")
        XCTAssertEqual(locked.pendingDeepLinkAccountID, "owner")

        let switched = makeModel()
        switched.loadDownloads = { [weak switched] in
            switched?.selectedAccount = { "other" }
            return true
        }
        switched.handleDeepLink(url)
        await switched.downloadsTap?.value
        XCTAssertNil(switched.router.requestedTab)
        XCTAssertNil(switched.pendingDeepLink)
    }

    func testANewerLinkTakesOverFromDownloads() async throws {
        let model = makeModel()
        model.loadDownloads = { true }
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://downloads")))
        let tap = model.downloadsTap
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/movie")))
        await tap?.value
        XCTAssertNil(model.router.requestedTab)
        XCTAssertNil(model.pendingDeepLink)
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "movie")
    }

    // MARK: Over Search

    func testATitleOpensInFrontOfSearch() async throws {
        let model = makeModel()
        let search = openSearch(over: model)
        search.presentItemDetail(contentId: "found")
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/movie")))
        XCTAssertNil(model.router.presentedItemDetail, "it would wait behind Search's title")
        XCTAssertEqual(search.itemDetailPath.count, 1)

        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://play/movie")))
        try await settle()
        XCTAssertNil(model.router.presentedPlayer)
        XCTAssertEqual(search.presentedPlayer?.contentId, "movie")

        // Search closed: its router is out of the way straight away.
        search.presentedPlayer = nil
        model.router.isSearchPageOpen = false
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/next")))
        XCTAssertEqual(model.router.presentedItemDetail?.contentId, "next")
    }

    func testPagesWaitForAVideoOpenedFromSearch() async throws {
        for link in ["vivid://item/movie", "vivid://downloads", "vivid://search?q=film"] {
            let model = makeModel()
            model.loadDownloads = { true }
            let search = openSearch(over: model)
            search.presentPlayer(contentId: "playing")
            let video = search.presentedPlayer?.id
            let url = try XCTUnwrap(URL(string: link))
            model.handleDeepLink(url)
            await model.downloadsTap?.value
            XCTAssertEqual(model.pendingDeepLink, url)
            XCTAssertEqual(search.presentedPlayer?.id, video)
            XCTAssertNil(search.presentedItemDetail)
            XCTAssertNil(model.router.requestedTab)
            XCTAssertNil(model.router.requestedSearch)

            search.presentedPlayer = nil
            model.openPendingDeepLink()
            await model.downloadsTap?.value
            XCTAssertNil(model.pendingDeepLink)
            XCTAssertTrue(search.presentedItemDetail != nil || model.router.requestedTab == .downloads
                || model.router.requestedSearch != nil)
        }
    }

    /// It would otherwise open once the newer link's own player closed.
    func testAPlayLinkTakesOverFromAWaitingPage() async throws {
        let model = makeModel()
        model.router.presentPlayer(contentId: "playing")
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://item/movie")))
        XCTAssertNotNil(model.pendingDeepLink)
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://play/other")))
        XCTAssertNil(model.pendingDeepLink)
    }

    func testASearchClosesATitleOpenedFromSearch() throws {
        let model = makeModel()
        let search = openSearch(over: model)
        search.presentItemDetail(contentId: "found")
        model.handleDeepLink(try XCTUnwrap(URL(string: "vivid://search?q=film")))
        XCTAssertNil(search.presentedItemDetail)
        XCTAssertEqual(model.router.requestedSearch?.query, "film")
    }

    /// The Search page over the tabs, as the shell and the page set it up.
    private func openSearch(over model: AppRootModel) -> AppRouter {
        let search = AppRouter()
        search.appRouter = model.router
        model.router.searchRouter = search
        model.router.isSearchPageOpen = true
        return search
    }
    #endif

    // MARK: Fixture

    private func makeModel() -> AppRootModel {
        let model = AppRootModel()
        model.router.authState = .authenticated
        model.returnLocked = { false }
        model.selectingAccount = { false }
        model.selectedAccount = { "owner" }
        #if os(iOS)
        model.openPlayer = OpenPlayer(accounts: { TVSavedAccountStore.shared })
        #endif
        return model
    }

    /// A play link opens its player a turn later.
    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(50))
    }

    private func hasOpenedATitle(_ model: AppRootModel) -> Bool {
        #if os(iOS)
        model.router.presentedItemDetail != nil || model.router.presentedPlayer != nil
        #else
        !model.router.path.isEmpty
        #endif
    }
}
