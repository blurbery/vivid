import SwiftUI

/// Vivid's page canvas: solid black on iPhone, iPad and Apple TV.
///
/// Vivid has one look. Earlier builds offered Graphite, Black and Native in
/// Settings and saved the choice on the device under
/// `vivid.appearance.theme.v1`. Nothing reads that key any more and nothing
/// removes it, so a saved choice is still there for an older build.
///
/// Keep this static: changing focus or scrolling must not animate the canvas.
/// Apple TV's Theme Mode draws its colour above it and fades back to it.
struct VividAppBackdrop: View {
    var body: some View {
        Color.black
            .environment(\.colorScheme, .dark)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
