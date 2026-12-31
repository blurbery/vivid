#if os(iOS)
import SwiftUI

/// Live on iPhone and the closed iPhone Duo, for Vivid's own channels: the
/// same page a playlist and Favourites have (`LiveTouchPhonePage`), listing
/// the channels the viewer has made.
struct LivePhonePage: View {
    let desk: LiveDesk
    /// How far down the guide is, kept across a fold.
    @State private var place = LiveTouchGuidePlace()

    var body: some View {
        LiveTouchPhonePage(desk: desk, section: .library, isEditingOrder: .constant(false), place: place)
    }
}
#endif
