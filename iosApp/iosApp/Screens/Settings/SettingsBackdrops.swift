import SwiftUI

/// The black canvas behind settings pages.
struct SettingsBackdrop: View {
    var body: some View {
        VividAppBackdrop()
    }
}

#if os(tvOS)
/// The black canvas behind Apple TV's top-level screens.
struct TVAppBackdrop: View {
    var body: some View {
        VividAppBackdrop()
    }
}
#endif
