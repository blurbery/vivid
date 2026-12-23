#if os(iOS)
import SwiftUI

/// Presents the full-screen player. It's applied at the app root and on the
/// detail sheet, and each payload names exactly one of them as its owner, so
/// closing the player never takes the detail underneath with it.
struct PlayerPresentationModifier: ViewModifier {
    @Bindable var router: AppRouter
    var detailPresentationID: UUID? = nil
    /// Lives as long as this site does, whatever covers it, so Picture in
    /// Picture restore knows which routers can still show a player.
    @State private var siteRegistration = PlayerSiteRegistration()

    func body(content: Content) -> some View {
        // Captured when the body runs, so a dismissal from SwiftUI clears
        // exactly the payload this cover was built for, even if the router
        // has moved on since.
        let shown = router.playerPresentation(forDetailID: detailPresentationID)
        let _ = registerRootSite()
        let cover = Binding<AppRouter.PlayerPresentation?>(
            get: { router.playerPresentation(forDetailID: detailPresentationID) },
            set: { newValue in
                if newValue == nil, let shownID = shown?.id {
                    router.dismissPlayerPresentation(id: shownID)
                }
            }
        )
        content.fullScreenCover(item: cover) { presentation in
            playerScreen(for: presentation)
        }
    }

    private func registerRootSite() {
        if detailPresentationID == nil { siteRegistration.bind(to: router) }
    }

    private func playerScreen(for presentation: AppRouter.PlayerPresentation) -> some View {
        PlayerView(
            handoffID: presentation.handoffID,
            contentId: presentation.contentId,
            presentationID: presentation.id,
            queueEntryID: presentation.queueEntryID,
            preferredFileId: presentation.fileId,
            preferredAudioTrackIndex: presentation.audioTrackIndex,
            preferredSubtitleTrackIndex: presentation.subtitleTrackIndex,
            startFromBeginning: presentation.startFromBeginning,
            resumePositionOverride: presentation.resumePosition,
            cardPosition: presentation.cardPosition,
            prefersLastUsedVersion: presentation.prefersLastUsedVersion,
            movieLimit: presentation.movieLimit,
            offlineDownloadId: presentation.offlineDownloadId,
            viewerStart: presentation.viewerStart,
            posterURLHint: presentation.posterURL,
            backdropURLHint: presentation.backdropURL,
            onDismissRequested: { router.dismissPlayerPresentation(id: presentation.id) }
        )
        // The player closes with its X button only, never a pull down. This
        // applies to the player cover alone, not the detail beneath it.
        .interactiveDismissDisabled()
        .onAppear {
            #if DEBUG
            DiagTrace.breadcrumb(.essential, category: .focus, tag: "PlayButton", message: "player cover appeared")
            #endif
            PlayerPresentationRestoration.recordPresentation(presentation, from: router)
        }
    }
}

/// Counts one root player site for its router while the site exists.
/// Registered from `body` rather than `init`, since SwiftUI can build and
/// throw away `@State` initial values; only the kept one is ever bound.
@MainActor
final class PlayerSiteRegistration {
    private var routerID: ObjectIdentifier?

    func bind(to router: AppRouter) {
        let id = ObjectIdentifier(router)
        guard routerID != id else { return }
        if let routerID { PlayerPresentationRestoration.rootSiteRemoved(routerID) }
        routerID = id
        PlayerPresentationRestoration.rootSiteAdded(id)
    }

    deinit {
        guard let routerID else { return }
        MainActor.assumeIsolated {
            PlayerPresentationRestoration.rootSiteRemoved(routerID)
        }
    }
}
#endif
