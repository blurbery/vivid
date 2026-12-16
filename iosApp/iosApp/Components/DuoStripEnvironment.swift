#if os(iOS)
import SwiftUI

extension View {
    /// Measures the iPhone Duo's side strip and control corner for the pages
    /// under this view, as the main tab shell does for its own, so a stack
    /// outside the shell (first-run setup and sign-in) centres its pages and
    /// stands its back button in the strip like the rest of the app. Place it
    /// on the stack's root, once. Does nothing off the Duo.
    func duoStripEnvironment() -> some View {
        onDuo { $0.modifier(DuoStripEnvironmentModifier()) }
    }
}

private struct DuoStripEnvironmentModifier: ViewModifier {
    @State private var strip: PhoneDuo.SideStrip?
    @State private var corner: PhoneDuo.ControlCorner?

    /// The window's size and safe areas, which decide where the strip is.
    private struct Frame: Equatable {
        let size: CGSize
        let insets: EdgeInsets
    }

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content
                .environment(\.duoSideStrip, strip)
                .environment(\.duoControlCorner, corner)
                .onChange(of: Frame(size: geometry.size, insets: geometry.safeAreaInsets), initial: true) {
                    strip = PhoneDuo.sideStrip(geometry)
                    corner = PhoneDuo.controlCorner(geometry)
                }
        }
        .readsDuoStatusArea()
    }
}
#endif
