import SwiftUI

/// The black canvas behind settings pages.
struct SettingsBackdrop: View {
    var body: some View {
        #if os(tvOS)
        // On Apple TV the room takes the colour of the small television.
        VividAppBackdrop().overlay { TVSettingsRoom() }
        #else
        VividAppBackdrop()
        #endif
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
