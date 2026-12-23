#if os(iOS)
import SwiftUI

/// VoiceOver in the iPhone and iPad player. Nothing here is drawn, and none
/// of it acts while VoiceOver is off.

/// Stands in for the video while the controls are hidden, which leaves
/// VoiceOver nothing else to land on: one element over the whole picture,
/// whose double tap shows the controls. It goes away as they appear.
///
/// It sorts after anything else on screen, so a Skip button or a notice is
/// read before it.
struct MobilePlayerVoiceOverSurface: View {
    let viewModel: PlayerViewModel
    let isHalfFolded: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        if voiceOverEnabled, viewModel.needsVoiceOverReveal(isHalfFolded: isHalfFolded) {
            Color.clear
                .ignoresSafeArea()
                .accessibilityElement()
                .accessibilityLabel("Player controls")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("player.show-controls")
                .accessibilitySortPriority(-1)
                .accessibilityAction { viewModel.revealControlsForVoiceOver() }
        }
    }
}

/// VoiceOver's escape gesture, which closes the player from any of its
/// elements, and the auto-hide as VoiceOver turns on or off.
struct MobilePlayerVoiceOver: ViewModifier {
    let viewModel: PlayerViewModel
    let onClose: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    func body(content: Content) -> some View {
        content
            // SwiftUI hands this to every element inside. An open popover or
            // sheet is a presentation of its own and takes the gesture first.
            .accessibilityAction(.escape) {
                viewModel.voiceOverEscaped(close: onClose)
            }
            .onChange(of: voiceOverEnabled) {
                viewModel.voiceOverStatusChanged()
            }
    }
}
#endif
