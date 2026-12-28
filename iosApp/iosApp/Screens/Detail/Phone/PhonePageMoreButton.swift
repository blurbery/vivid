import SwiftUI

#if !os(tvOS)
/// A row a page adds to its More button, after Start Over.
struct MobileMoreAction {
    let title: LocalizedStringKey
    let icon: String
    let action: () -> Void
}

extension EnvironmentValues {
    /// Set by a page with another row for `MobilePageMoreButton`.
    @Entry var mobileMoreAction: MobileMoreAction? = nil
    /// Set by a series page, whose More button offers Add to Live while the
    /// Live tab is on.
    @Entry var mobileMoreLive: (() -> LiveCandidate?)? = nil
}

/// More on series and season pages, the same button movie pages have. Shown
/// only while it has a row, and never in the iPad hero, which has its own
/// More menu. Add to Live counts as a row while the Live tab is on.
struct MobilePageMoreButton: View {
    let startOver: (() -> Void)?

    @Environment(\.mobileMoreAction) private var extra
    @Environment(\.mobileMoreLive) private var live
    @Environment(\.liveIsOn) private var liveIsOn

    var body: some View {
        let live = liveIsOn ? live : nil
        if startOver != nil || extra != nil || live != nil {
            MobileNamedMenu(caption: "More") {
                MobileStartOverMenuButton(action: startOver)
                if let live {
                    AddToLiveMenuRow(candidate: live)
                }
                if let extra {
                    Button(action: extra.action) {
                        Label(extra.title, systemImage: extra.icon)
                    }
                }
            }
            .mobileMovesToMore()
        }
    }
}

/// Start Over as the first row of a More menu, shown only while there's
/// something to resume.
struct MobileStartOverMenuButton: View {
    let action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) {
                Label("Start Over", systemImage: "backward.end.fill")
            }
        }
    }
}
#endif
