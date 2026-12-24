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
}

/// More on series and season pages, the same button movie pages have. Shown
/// only while it has a row, and never in the iPad hero, which has its own
/// More menu.
struct MobilePageMoreButton: View {
    let startOver: (() -> Void)?

    @Environment(\.mobileMoreAction) private var extra

    var body: some View {
        if startOver != nil || extra != nil {
            MobileNamedMenu(caption: "More") {
                MobileStartOverMenuButton(action: startOver)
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
