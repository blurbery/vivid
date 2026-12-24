#if os(iOS)
import SwiftUI

/// Presents the full-screen player. It's applied at the app root and on the
/// detail sheet, and each payload names exactly one of them as its owner, so
/// closing the player never takes the detail underneath with it.
struct PlayerPresentationModifier: ViewModifier {
    @Bindable var router: AppRouter
    var detailPresentationID: UUID? = nil
    /// Behind this site is Who's watching (`PlayerOverSelectorModifier`), so
    /// it shows only a player Picture in Picture brings back.
    var isOverSelector = false
    /// Lives as long as this site does, whatever covers it, so Picture in
    /// Picture restore knows which routers can still show a player.
    @State private var siteRegistration = PlayerSiteRegistration()

    func body(content: Content) -> some View {
        // Captured when the body runs, so a dismissal from SwiftUI clears
        // exactly the payload this cover was built for, even if the router
        // has moved on since.
        let shown = presentation
        let _ = registerRootSite()
        let cover = Binding<AppRouter.PlayerPresentation?>(
            get: { presentation },
            set: { newValue in
                if newValue == nil, let shownID = shown?.id {
                    dismissPlayer(shownID)
                }
            }
        )
        content.fullScreenCover(item: cover) { presentation in
            playerScreen(for: presentation)
        }
    }

    private var presentation: AppRouter.PlayerPresentation? {
        let presentation = router.playerPresentation(forDetailID: detailPresentationID)
        guard isOverSelector else { return presentation }
        return presentation?.id == PlayerPresentationRestoration.reopenedID ? presentation : nil
    }

    /// Who's watching has just taken this site's place, so the cover goes
    /// with it in one step. Closing the cover by itself as well would show
    /// the page under it on the way out. `onDisappear` clears the payload.
    private func dismissPlayer(_ id: UUID) {
        guard isOverSelector || !TVSavedAccountStore.shared.showsSelector else { return }
        router.dismissPlayerPresentation(id: id)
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
            edition: presentation.edition,
            prefersLastUsedVersion: presentation.prefersLastUsedVersion,
            movieLimit: presentation.movieLimit,
            offlineDownloadId: presentation.offlineDownloadId,
            downloadStandIn: presentation.downloadStandIn,
            viewerStart: presentation.viewerStart,
            posterURLHint: presentation.posterURL,
            backdropURLHint: presentation.backdropURL,
            onDismissRequested: { dismissPlayer(presentation.id) }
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
        .onDisappear {
            if TVSavedAccountStore.shared.showsSelector {
                router.dismissPlayerPresentation(id: presentation.id)
            }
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
