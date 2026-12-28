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

    /// The preview's place with the page's own buttons on it. The picture
    /// sits above the page, so `controls` are drawn over it at the preview's
    /// size, also while nothing plays.
    func livePreviewSlot(cornerRadius: CGFloat, @ViewBuilder controls: () -> some View) -> some View {
        livePreviewSlot(cornerRadius: cornerRadius).overlay { controls() }
    }
}
