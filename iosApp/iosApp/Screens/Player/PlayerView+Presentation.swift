import SwiftUI
#if os(tvOS)
import UIKit
#endif

/// Appearing and disappearing, the first-playback report and closing the
/// player.
extension PlayerView {
    // MARK: Presentation

    func presentationDidAppear() {
        ThemeMusicCenter.shared.videoPlayerDidAppear()
        #if os(tvOS)
        isOnScreen = true
        updateIdleTimer(for: scenePhase)
        #endif
        #if os(iOS)
        // Coming back from Picture in Picture shows this cover again for a
        // session that never stopped. Take over that model as it is, without
        // making a new one or loading anything.
        if let resumed = PlayerPresentationRestoration.consumeAdoption(presentationID: presentationID) {
            player = resumed
            attachMobilePresentation(to: resumed)
            // VoiceOver may have turned on or off while the cover was gone.
            resumed.voiceOverStatusChanged()
            // A server Stop or Terminate that arrived during the restore set
            // its token before this cover could observe it.
            if resumed.remoteDismissToken != nil { closePlayer() }
            return
        }
        #endif
        let model = modelForThisPresentation()
        #if os(iOS)
        attachMobilePresentation(to: model)
        #endif
        if let handoffID, !DeviceHandoff.shared.attach(model, id: handoffID) {
            DeviceHandoff.shared.cancel(id: handoffID)
            closePlayer()
            return
        }
        #if os(tvOS)
        PlayOnReceiver.shared.player = model
        #endif
        model.applyArtworkURLHints(posterURL: posterURLHint, backdropURL: backdropURLHint)
        // Appearing asks for nothing by itself: the load plays through a
        // hold only on the stamp of the viewer's own action, if there was one.
        viewerStart?.pendingPlayer?.playerArrived()
        model.presentationViewerStart = viewerStart
        model.loadAndPlay(
            contentId: contentId,
            presentationID: presentationID,
            queueEntryID: queueEntryID,
            onQueueStartRejected: { closePlayer() },
            preferredFileId: preferredFileId,
            preferredAudioTrackIndex: preferredAudioTrackIndex,
            preferredSubtitleTrackIndex: preferredSubtitleTrackIndex,
            startFromBeginning: startFromBeginning,
            resumePositionOverride: resumePositionOverride,
            cardPosition: cardPosition,
            edition: edition,
            prefersLastUsedVersion: prefersLastUsedVersion,
            movieLimit: movieLimit,
            offlineDownloadId: offlineDownloadId,
            downloadStandIn: downloadStandIn
        )
    }

    /// The model this appearance plays with: the current one, or a fresh one
    /// when the current one can't be used for another presentation.
    private func modelForThisPresentation() -> PlayerViewModel {
        guard player.needsReplacementForPresentation else { return player }
        let fresh = PlayerViewModel()
        player = fresh
        return fresh
    }

    func presentationDidDisappear() {
        ThemeMusicCenter.shared.videoPlayerDidDisappear()
        #if os(tvOS)
        isOnScreen = false
        UIApplication.shared.isIdleTimerDisabled = false
        peekHideTask?.cancel()
        peekHideTask = nil
        #endif
        #if os(iOS)
        brightness.restore()
        player.playerPresentationDidDisappear()
        orientation.deactivatePlayer()
        #else
        if PlayOnReceiver.shared.player === player { PlayOnReceiver.shared.player = nil }
        player.cleanup()
        #endif
        #if os(tvOS)
        // A detail or Home read started by this same disappearance could
        // overtake cleanup's final progress write and cache the old watched
        // state. So the affected items are noted now, and the caches are only
        // cleared and reloaded once the session bridge has finished writing.
        // The media server knows nothing of a recording, so it's asked nothing.
        let played: Set<String> = player.contentIdsNeedingDetailRefresh.isEmpty
            ? (player.isPlayingRecording ? [] : [contentId])
            : player.contentIdsNeedingDetailRefresh
        let finished = player.completedContentIdsNeedingDetailAdvance
        Task { @MainActor in
            await player.waitForCleanupCompletion()
            await Self.refreshScreensAfterPlayback(played: played, finished: finished)
        }
        #endif
    }

    #if os(tvOS)
    /// Keeps the screen awake while the player is up, paused or not, until
    /// playback has stopped for good (`PlayerViewModel.allowsDeviceSleep`).
    func updateIdleTimer(for phase: ScenePhase) {
        UIApplication.shared.isIdleTimerDisabled = phase == .active && !player.allowsDeviceSleep
    }

    @MainActor
    static func refreshScreensAfterPlayback(played: Set<String>, finished: [String: ContinuousClock.Instant]) async {
        // A Home request may have begun as the cover went away. Retire it
        // before asking for the Continue Watching row the finished write
        // produced.
        StartupContentPrefetcher.invalidateHomeSectionsInFlight()
        ResponseCache.shared.remove(CacheKey.homeSections)
        NotificationCenter.default.post(name: .homeSectionsShouldRefresh, object: nil)

        let reloaded = await ItemDetailCache.shared.refreshAfterPlayback(contentIds: played)
        let event = TVPlaybackStateRefreshEvent(refreshedContentIds: reloaded, completions: finished)
        NotificationCenter.default.post(name: .tvPlaybackStateDidRefresh, object: event)
    }
    #endif

    func reportFirstPlayback(_ playing: Bool) {
        guard playing, !hasReportedPlayback else { return }
        hasReportedPlayback = true
        onPlaybackStarted?()
    }

    func closePlayer() {
        if let live {
            live.playback.returnToPreview()
            return
        }
        #if os(iOS)
        orientation.refreshInterfaceOrientation()
        let phoneInLandscape = UIDevice.current.userInterfaceIdiom == .phone
            && orientation.observedOrientation == .landscape
        if phoneInLandscape {
            var still = Transaction(animation: nil)
            still.disablesAnimations = true
            UIView.performWithoutAnimation {
                withTransaction(still) {
                    orientation.deactivatePlayer()
                    finishClosing(endingSession: true)
                }
            }
            return
        }
        orientation.deactivatePlayer()
        #endif
        finishClosing(endingSession: true)
    }

    #if os(iOS)
    /// Picture in Picture is taking the video from the player's own button.
    /// The cover closes at once, without sliding down, so the page underneath
    /// shows while the window flies into its corner. The session carries on
    /// in the window: `playerPresentationDidDisappear` sees the engagement
    /// and puts `cleanup()` off until the window closes.
    func minimiseForPictureInPicture() {
        // Only for the start that asked for it and is still under way: a
        // cover adopting this session after a restore sees the token change
        // from its placeholder model's, and a start that has already failed
        // leaves the player up for its notice.
        guard player.pictureInPictureMinimisePending else { return }
        guard PictureInPictureCoordinator.shared.ownsEngagedSession(player) else {
            // PiP ended before the cover could close, so it stays.
            player.pictureInPictureMinimisePending = false
            return
        }
        player.pictureInPictureCoverWillClose()
        var still = Transaction(animation: nil)
        still.disablesAnimations = true
        UIView.performWithoutAnimation {
            withTransaction(still) {
                orientation.deactivatePlayer()
                finishClosing(endingSession: false)
            }
        }
    }
    #endif

    private func finishClosing(endingSession: Bool) {
        if endingSession { player.cleanup() }
        guard let onDismissRequested else {
            dismiss()
            return
        }
        onDismissRequested()
    }
}
