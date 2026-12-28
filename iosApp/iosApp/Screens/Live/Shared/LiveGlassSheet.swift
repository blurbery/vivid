#if os(iOS)
import SwiftUI

extension View {
    /// `vividGlassSheet` as dark as Vivid's tab bar and round buttons. A
    /// sheet's glass comes out lighter than those over Live's black page, and
    /// a pushed page's lighter again, so it's shaded down to match them.
    func liveGlassSheet(startsTall: Bool = false) -> some View {
        presentationBackground {
            ZStack {
                Color.clear.vividGlass(in: Rectangle())
                Color.black.opacity(0.4)
            }
        }
        .presentationDetents(startsTall ? [.vividGlassTall] : [.medium, .vividGlassTall])
        .presentationDragIndicator(.visible)
    }
}
#endif
