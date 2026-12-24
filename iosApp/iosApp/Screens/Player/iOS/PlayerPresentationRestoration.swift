#if os(iOS)
import Foundation
import OSLog
import SwiftUI

/// Puts the full-screen player back when Picture in Picture restores it.
///
/// The player is a `fullScreenCover` driven by `AppRouter.presentedPlayer`,
/// and once that cover has gone, `PictureInPictureCoordinator` is what keeps
/// the engaged `PlayerViewModel` alive. A restore has to do two things at
/// once: show the cover again, and have the `PlayerView` it mounts take over
/// that same view model. A `PlayerView` left to itself makes a new view model
/// and calls `loadAndPlay`, which would start the title again from its resume
/// point instead of carrying on the session already playing.
///
/// There's one router, one cover and one engaged player at a time, so this is
/// a main-actor namespace with static state.
@MainActor
enum PlayerPresentationRestoration {
    /// A view model waiting for the next `PlayerView` of the same title, and
    /// the presentation written to bring that view up.
    private struct StagedAdoption {
        let viewModel: PlayerViewModel
        weak var router: AppRouter?
        let presentationID: UUID
    }

    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "com.vivid.app",
        category: "PictureInPicture"
    )

    /// The router that owns the player cover. Held weakly: restoring must
    /// never be what keeps the app's navigation alive.
    private static weak var presenter: AppRouter?
    /// The app's own router, for when `presenter` belongs to a page that has
    /// closed since, such as Search with its own router: Picture in Picture
    /// keeps playing after the player closes, so that page can go first.
    private static weak var fallbackPresenter: AppRouter?
    /// How many root player sites (`PlayerPresentationModifier` without a
    /// detail) each router has in the view tree. A router with none, such as
    /// a closed Search page's, can't show a cover, so a restore written to
    /// it would never mount.
    private static var mountedSites: [ObjectIdentifier: Int] = [:]

    /// The payload the current player was shown with, recorded where it's
    /// presented. `PlayerView`'s own parameters lack `returnToContentId`, so
    /// they can't rebuild it.
    private static var recordedPayload: AppRouter.PlayerPresentation?

    /// Held strongly on purpose. Between AVKit's stop and SwiftUI mounting
    /// the cover, the coordinator has already unpinned the view model and
    /// nothing else keeps it alive.
    private static var staged: StagedAdoption?

    /// The presentation the latest restore wrote.
    private(set) static var reopenedID: UUID?

    static func recordPresentation(_ payload: AppRouter.PlayerPresentation, from router: AppRouter) {
        presenter = router
        fallbackPresenter = router.appRouter ?? router
        recordedPayload = payload
    }

    static func rootSiteAdded(_ routerID: ObjectIdentifier) {
        mountedSites[routerID, default: 0] += 1
    }

    static func rootSiteRemoved(_ routerID: ObjectIdentifier) {
        guard let count = mountedSites[routerID] else { return }
        mountedSites[routerID] = count > 1 ? count - 1 : nil
    }

    /// The router a restore can show the player through: the one it was
    /// shown from while that page is still up, otherwise the app's.
    private static var liveRouter: AppRouter? {
        [presenter, fallbackPresenter].lazy
            .compactMap { $0 }
            .first { mountedSites[ObjectIdentifier($0), default: 0] > 0 }
    }

    /// Shows the full-screen player again for a view model AVKit is
    /// restoring. `false` means there's nowhere to show it, and the caller
    /// must end the session rather than let it play with no screen.
    ///
    /// While Who's watching shows, only a video allowed to carry on past it
    /// comes back, over it and through the app's own router: the page the
    /// player was opened from is gone or going.
    static func reopen(_ viewModel: PlayerViewModel, accounts: TVSavedAccountStore? = nil) -> Bool {
        let accounts = accounts ?? TVSavedAccountStore.shared
        let isOverSelector = accounts.showsSelector
        if isOverSelector, !accounts.selectorKeepsVideo {
            log.info("PiP restore refused behind the profile selector")
            return false
        }
        guard let router = isOverSelector ? fallbackPresenter : liveRouter, let payload = recordedPayload else {
            log.error("No player presentation owner available for a PiP restore")
            return false
        }
        // The player closed for PiP cleared the router's slot, so anything in
        // it now is a newer Play that hasn't bound yet. It wins: taking its
        // slot would answer AVKit for the old title and drop the new one.
        // Its own payload can still be there while its cover goes with the shell.
        guard router.presentedPlayer == nil || (isOverSelector && router.presentedPlayer?.id == payload.id) else {
            log.info("PiP restore found a newer player request; ending the PiP session")
            return false
        }
        // A new id makes `fullScreenCover(item:)` present again, even while
        // the router still holds the old payload.
        var presentation = payload.reopened()
        staged = StagedAdoption(
            viewModel: viewModel,
            router: router,
            presentationID: presentation.id
        )
        // The detail the player came from may have closed during PiP. Return
        // above whatever detail is showing now, never a sheet that's gone.
        presentation.detailPresentationID = isOverSelector ? nil : router.presentedItemDetail?.id
        reopenedID = presentation.id
        // No slide up. AVKit holds its window until the cover reports it's on
        // screen and only then flies the video back into it, so an animated
        // presentation would run first and the window's flight after it. An
        // instant cover lets AVKit's own animation be the whole transition,
        // the same way the player leaves when PiP starts.
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        withTransaction(still) {
            router.presentedPlayer = presentation
        }
        return true
    }

    /// A newer Play may select the same title with a different file or
    /// duration limit. Only the cover created by reopen owns this session.
    static func consumeAdoption(presentationID: UUID?) -> PlayerViewModel? {
        guard let adoption = staged else { return nil }
        guard adoption.router?.presentedPlayer?.id == adoption.presentationID else {
            staged = nil
            adoption.viewModel.cleanup()
            return nil
        }
        guard presentationID == adoption.presentationID else { return nil }
        staged = nil
        return adoption.viewModel
    }

    /// Drops the staged view model when it's being torn down, so a restore
    /// SwiftUI never mounted can't keep the whole playback graph alive. The
    /// presentation written for it goes too: mounting late, with nothing to
    /// adopt, it would start the title again as a new session.
    static func discardAdoption(for viewModel: PlayerViewModel) {
        guard let adoption = staged, adoption.viewModel === viewModel else { return }
        staged = nil
        adoption.router?.dismissPlayerPresentation(id: adoption.presentationID)
    }
}

extension AppRouter.PlayerPresentation {
    /// The same presentation under a new identity. The memberwise
    /// initialiser gives every value a fresh `id`, so
    /// `fullScreenCover(item:)` sees a new presentation.
    ///
    /// The viewer's start stamp isn't carried: coming back from Picture in
    /// Picture isn't asking for the title again, so a cover that finds
    /// nothing to adopt and loads afresh opens paused while playback is held.
    func reopened() -> Self {
        Self(
            contentId: contentId,
            fileId: fileId,
            audioTrackIndex: audioTrackIndex,
            subtitleTrackIndex: subtitleTrackIndex,
            startFromBeginning: startFromBeginning,
            resumePosition: resumePosition,
            cardPosition: cardPosition,
            edition: edition,
            prefersLastUsedVersion: prefersLastUsedVersion,
            movieLimit: movieLimit,
            returnToContentId: returnToContentId,
            offlineDownloadId: offlineDownloadId,
            downloadStandIn: downloadStandIn,
            detailPresentationID: detailPresentationID,
            posterURL: posterURL,
            backdropURL: backdropURL
        )
    }
}
#endif
