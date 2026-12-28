#if os(tvOS)
import SwiftUI

/// Live on Apple TV: the preview and the focused title over the guide.
struct TVLivePage: View {
    let focusRequest: Int
    let isTopMenuFocused: Bool
    let onTopMenuFocusRequest: () -> Void

    var body: some View {
        LivePlayerHost { Color.black }
    }
}
#endif
