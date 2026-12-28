import SwiftUI

/// Holds Live's page and its one player. The page marks where the preview
/// goes with `livePreviewSlot(cornerRadius:)`, and the player grows out of
/// that slot to full screen and shrinks back into it.
struct LivePlayerHost<Page: View>: View {
    @ViewBuilder let page: Page
    @State private var playback = LivePlayback.shared

    var body: some View { page }
}

extension View {
    /// The preview's place on the page. Black until something plays.
    func livePreviewSlot(cornerRadius: CGFloat) -> some View {
        background(Color.black, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The same, with the page's buttons over the picture. The player's own
    /// host draws `controls` above its video.
    func livePreviewSlot<Controls: View>(cornerRadius: CGFloat, @ViewBuilder controls: () -> Controls) -> some View {
        livePreviewSlot(cornerRadius: cornerRadius).overlay { controls() }
    }
}
