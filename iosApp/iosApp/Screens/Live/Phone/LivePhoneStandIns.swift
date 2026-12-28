#if os(iOS)
import SwiftUI

// Delete this file when `feat/live-player` is merged, which brings the real
// overload in LivePlayerHost.swift.

extension View {
    /// The preview's place with the page's buttons over the picture.
    func livePreviewSlot<Controls: View>(cornerRadius: CGFloat, @ViewBuilder controls: () -> Controls) -> some View {
        livePreviewSlot(cornerRadius: cornerRadius).overlay { controls() }
    }
}
#endif
