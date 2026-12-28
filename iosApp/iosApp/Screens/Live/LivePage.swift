#if os(iOS)
import SwiftUI

/// Live on iPhone, iPad and iPhone Duo. The page's width picks the layout, so
/// folding, Split View and resizing all follow one rule. The player sits
/// outside the choice, so it keeps playing through it.
struct LivePage: View {
    static let wideWidth: CGFloat = 700

    var body: some View {
        LivePlayerHost {
            GeometryReader { proxy in
                if proxy.size.width >= Self.wideWidth {
                    LiveWidePage()
                } else {
                    LivePhonePage()
                }
            }
        }
        // Saved timetables show straight away, and the rest loads.
        .onAppear { LiveStore.shared.pageAppeared() }
    }
}
#endif
