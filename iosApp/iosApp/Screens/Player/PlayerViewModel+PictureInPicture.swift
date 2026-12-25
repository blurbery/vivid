import Foundation
import OSLog

#if os(iOS)
/// Picture in Picture on iPhone and iPad: keeping the session alive while the
/// full-screen player is gone, and answering AVKit's restore request
/// truthfully.
///
/// AVKit takes the PiP window down whatever the restore answer is, so a
/// `true` with nothing behind it would leave the engine playing to no
/// surface with the server session still open.
extension PlayerViewModel {
    func playerPresentationDidAppear() {
        isPlayerPresentationVisible = true
        closedForPictureInPictureStart = false
        pictureInPictureMinimisePending = false
        // A cover that adopts this session after a restore must not take the
        // token left from the start that closed the last one as a new request.
        pictureInPictureMinimiseToken = nil
        openPlayer.arrived(self)
        // Only reached once SwiftUI has really mounted the cover (for a
        // restore, through `PlayerPresentationRestoration.consumeAdoption`).
        // That's the first moment AVKit's restore can honestly succeed.
        resolvePendingPictureInPictureRestore(true)
        // A reset while the cover was gone had no window to open Lucid in.
        rebuildAfterMediaServicesResetIfNeeded()
    }

    /// SwiftUI can remove the full-screen player while AVKit is moving the
    /// same engine into PiP. Teardown waits only for that exact engagement,
    /// owned by this view model; every ordinary dismissal cleans up now.
    func playerPresentationDidDisappear() {
        isPlayerPresentationVisible = false
        // A restore in flight is bringing this same session back in a new
        // cover; the old one finishing its exit must not end it.
        if pendingRestoreCompletion != nil {
            Self.logger.info("Deferring player cleanup while a PiP restore is pending")
            return
        }
        openPlayer.left(self)
        guard PictureInPictureCoordinator.shared.ownsEngagedSession(self) else {
            cleanup()
            return
        }
        Self.logger.info("Deferring player cleanup while Vivid PiP is engaged")
    }

    func pictureInPictureEngagementDidEnd() {
        guard !isPlayerPresentationVisible else { return }
        // A restore still in flight owns the outcome: AVKit can report the
        // stop before the re-presented cover mounts, and cleaning up here
        // would end the very session the viewer asked to come back to. The
        // restore timeout is the backstop if the cover never arrives.
        guard pendingRestoreCompletion == nil else {
            Self.logger.info("Deferring player cleanup while a PiP restore is still pending")
            return
        }
        cleanup()
    }

    /// Returns once `cleanup()` has sent its last writes, or after `limit`.
    /// Writes still running then are left to finish, not cancelled.
    func waitForCleanupCompletion(upTo limit: Duration) async {
        let (finished, continuation) = AsyncStream.makeStream(of: Void.self)
        Task {
            await waitForCleanupCompletion()
            continuation.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            continuation.finish()
        }
        for await _ in finished {}
        timer.cancel()
    }

    /// Answers AVKit's restore request for this session.
    func restorePictureInPictureUserInterface(_ completion: @escaping (Bool) -> Void) {
        guard !isDisposed else {
            completion(false)
            return
        }
        // Automatic PiP from inline never removed the cover, so it's already
        // the interface AVKit is asking for.
        if isPlayerPresentationVisible {
            completion(true)
            return
        }
        guard PlayerPresentationRestoration.reopen(self) else {
            Self.logger.error("PiP restore found no player presentation owner; ending the session")
            completion(false)
            // Nothing can come back, so tear down now rather than wait for a
            // stop callback while playback carries on with no surface.
            cleanup()
            return
        }
        Self.logger.info("PiP restore re-presenting the full-screen player")
        // Asking the router to re-present isn't the same as the cover being
        // on screen: another full-screen cover can keep SwiftUI from mounting
        // this one. Reporting success then would leave AVKit's window gone,
        // the player's postponed clean-up skipped because the restore
        // "worked", and a playing session waiting for good for a surface to
        // adopt it. AVKit's handler is held until `playerPresentationDidAppear`
        // confirms the adoption, or the timeout ends the session.
        resolvePendingPictureInPictureRestore(false)
        pendingRestoreCompletion = completion
        openPlayer.arrived(self)
        pendingRestoreTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.pictureInPictureRestoreTimeoutNanoseconds)
            guard !Task.isCancelled else { return }
            self?.abandonPictureInPictureRestore()
        }
    }

    /// Answers AVKit's held restore handler at most once and stops the timeout.
    func resolvePendingPictureInPictureRestore(_ didRestore: Bool) {
        pendingRestoreTimeoutTask?.cancel()
        pendingRestoreTimeoutTask = nil
        guard let completion = pendingRestoreCompletion else { return }
        pendingRestoreCompletion = nil
        completion(didRestore)
    }

    /// The re-presented cover never mounted. AVKit has taken the PiP window
    /// down anyway, so the session ends here (final progress and the server
    /// session's stop) rather than playing on with no surface.
    private func abandonPictureInPictureRestore() {
        guard pendingRestoreCompletion != nil else { return }
        Self.logger.error("PiP restore never mounted the player; ending the session")
        PlayerPresentationRestoration.discardAdoption(for: self)
        resolvePendingPictureInPictureRestore(false)
        cleanup()
    }

    /// The viewer tapped PiP and AVKit is starting it. The full-screen
    /// player is asked to close now, as the window flies out, so the page
    /// underneath and the rest of the app can be used while the video plays
    /// on in the window. The session stays open: the cover's disappearance
    /// defers `cleanup()` to the end of the engagement, and AVKit's restore
    /// button presents the player again.
    func pictureInPictureWillStartFromPlayer() {
        guard !isDisposed, isPlayerPresentationVisible,
              PictureInPictureCoordinator.shared.ownsEngagedSession(self) else { return }
        pictureInPictureMinimisePending = true
        pictureInPictureMinimiseToken = UUID()
    }

    /// The cover is closing for the PiP start now. Only from here does the
    /// session count as having no player on screen: a restore tapped while
    /// the cover goes re-presents it, and a start failure brings it back.
    func pictureInPictureCoverWillClose() {
        pictureInPictureMinimisePending = false
        isPlayerPresentationVisible = false
        closedForPictureInPictureStart = true
        openPlayer.left(self)
    }

    /// The coordinator stopped the window to rebuild its controller for a new
    /// picture, such as the engine moving between its native and software
    /// routes. That isn't the viewer ending playback: with the player closed
    /// for PiP, it comes back through the restore path, whose wait also holds
    /// off the cleanup the ended engagement asks for next.
    func pictureInPictureStoppedForRebind() {
        guard !isDisposed, !isPlayerPresentationVisible, pendingRestoreCompletion == nil else { return }
        Self.logger.info("PiP stopped for a rebind with no player cover; bringing the player back")
        restorePictureInPictureUserInterface { _ in }
    }

    /// A server Stop or Terminate normally closes the player through
    /// `remoteDismissToken`, which only a mounted cover acts on. Once PiP
    /// has closed the cover, nothing would, leaving a paused window and an
    /// open server session, so the session ends here as well. `cleanup()`
    /// also takes the PiP window down. The caller still sets the token, for
    /// a cover that is still closing for a PiP start. A restore on its way
    /// is left to the token: the adopting cover checks it as it takes the
    /// session over.
    func endRemotelyDismissedSessionWithoutCover() {
        guard !isPlayerPresentationVisible, pendingRestoreCompletion == nil else { return }
        Self.logger.info("Remote stop with no player cover; ending the PiP session")
        cleanup()
    }

    /// AVKit tells only its delegate when Picture in Picture fails to start,
    /// so the button would just look broken. The failure shows as a notice,
    /// like a refused replan.
    func reportPictureInPictureStartFailure(_ failure: PictureInPictureCoordinator.StartFailure) {
        guard !isDisposed else { return }
        if pictureInPictureMinimisePending {
            // The failure beat the cover's close, so the player never left
            // and shows the notice where it is. Its close request is dropped.
            pictureInPictureMinimisePending = false
        } else if closedForPictureInPictureStart, !isPlayerPresentationVisible {
            // The cover already closed for this start. Bring the same session
            // back through the restore path, which also holds off the
            // cleanup the failed engagement is about to ask for.
            closedForPictureInPictureStart = false
            restorePictureInPictureUserInterface { _ in }
        }
        switch failure {
        case .notReady:
            showNotice(
                title: String(localized: "Picture in Picture not ready"),
                message: String(localized: "This video isn't ready for Picture in Picture yet. Try again in a moment."),
                tone: .warning,
                duration: 4
            )
        case .failed:
            showNotice(
                title: String(localized: "Picture in Picture failed"),
                message: String(localized: "iOS couldn't start Picture in Picture for this video."),
                tone: .warning,
                duration: 5
            )
        }
    }
}
#endif
