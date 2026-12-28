#if os(iOS)
import SwiftUI

/// The iPhone and iPad parts of the player: the tap before loading, the
/// Picture in Picture hooks, the rotation buttons and the early close button.
extension PlayerView {
    // MARK: iPhone and iPad

    func revealControlsBeforeLoad() {
        // Once loaded, MobilePlayerGestureLayer handles taps. Until it's
        // there, a tap still has to show the controls.
        if player.isLoading || hasFailure {
            player.toggleControls(cause: .loadingTap)
        }
    }

    /// Hooks a model up to this cover: orientation, presentation and
    /// Picture in Picture, in that order.
    func attachMobilePresentation(to model: PlayerViewModel) {
        orientation.activatePlayer()
        model.playerPresentationDidAppear()
        hookUpPictureInPicture(to: model)
    }

    /// The single place the PiP hooks are installed, so the restore and
    /// start-failure handlers can't end up on one path and missing from the
    /// other.
    func hookUpPictureInPicture(to model: PlayerViewModel) {
        let playback = live?.playback
        PictureInPictureCoordinator.shared.bind(
            engine: model.vividEngine,
            owner: model,
            onEngagementEnded: { [weak model] in
                model?.pictureInPictureEngagementDidEnd()
            },
            onRestoreUserInterface: { [weak model] completion in
                // With the engaged player gone, AVKit must hear that the
                // interface did not come back.
                guard let model else { return completion(false) }
                // Live's page never went, so back from the window is back to
                // full screen.
                playback?.expand()
                model.restorePictureInPictureUserInterface(completion)
            },
            onStartFailure: { [weak model] failure in
                model?.reportPictureInPictureStartFailure(failure)
            },
            onStartedFromPlayer: { [weak model] in
                model?.pictureInPictureWillStartFromPlayer()
            },
            onStoppedForRebind: { [weak model] in
                model?.pictureInPictureStoppedForRebind()
            }
        )
    }

    var rotationButtons: some View {
        MobilePlayerRotationControls(
            orientationCoordinator: orientation,
            isVisible: player.shouldShowMobilePlayerChrome && duoTabletop == nil
        ) {
            player.resumeAutoHide()
        }
        .padding(.horizontal)
        .padding(.top)
    }

    /// The close button for loading and Next Up, shown by a tap. It matches
    /// the close button in `MobilePlayerControls`' top strip in place, size
    /// and glass, so the two look like one control.
    var earlyCloseButton: some View {
        HStack {
            Button(action: closePlayer) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: VividTheme.topBarIconHitSize, height: VividTheme.topBarIconHitSize)
            }
            .buttonStyle(MobilePlayerGlassButtonStyle())
            .accessibilityLabel("Close Player")
            .accessibilityIdentifier("player.close")

            Spacer()
        }
        .padding(.horizontal)
        .padding(.top)
        .transition(.opacity)
        .modifier(MobilePlayerChromeVisibility(isVisible: player.shouldShowMobilePlayerChrome))
    }
}
#endif
