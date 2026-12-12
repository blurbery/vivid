#if os(iOS)
import SwiftUI
import UIKit

/// An X or back button on the iPhone Duo, under the connectivity icon and
/// centred on the same line as the status icons: in the side strip on the
/// cover and in landscape, in the top corner in portrait. It fills the window
/// and measures from its edge, so it lands in the same place whether or not
/// the page it sits on ignores the safe area.
struct DuoStripButton: View {
    let corner: PhoneDuo.ControlCorner
    let systemName: String
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        let fromEdge = PhoneDuo.ControlCorner.centreFromEdge
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: systemName == "chevron.left" ? 17 : 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: PhoneDuo.stripControlWidth, height: PhoneDuo.stripControlWidth)
                .vividGlass(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(DuoPressButtonStyle())
        .accessibilityLabel(accessibilityLabel)
        .frame(width: 2 * fromEdge)
        .padding(.top, corner.top)
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: corner.edge == .trailing ? .topTrailing : .topLeading
        )
        .ignoresSafeArea()
    }
}

/// Press feedback for a button on the Duo's platter glass. The UIKit glass
/// can't react to a touch itself, so the button shrinks and dims a little
/// while it's held.
struct DuoPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    /// `DuoPressButtonStyle` wherever the platter glass is used, or the
    /// plain button style, for buttons drawn on glass.
    @ViewBuilder
    func plainOrDuoPressButtonStyle() -> some View {
        if PhoneDuo.usesPlatterGlass {
            buttonStyle(DuoPressButtonStyle())
        } else {
            buttonStyle(.plain)
        }
    }

    /// On the iPhone Duo, when the tab bar sits in the strip beside the
    /// screen, a page's tabs move to the bottom, ending as far above the
    /// bottom of the screen as the side tab bar does.
    func duoBottomPageTabs<Tabs: View>(isActive: Bool, @ViewBuilder tabs: () -> Tabs) -> some View {
        modifier(DuoBottomPageTabsModifier(isActive: isActive, tabs: tabs()))
    }

    /// Moves a pushed page's back button under the iPhone Duo's status
    /// icons. Does nothing on a stack's first page or off the Duo.
    func duoStripBackButton() -> some View {
        modifier(DuoStripBackButtonModifier())
    }
}

private struct DuoBottomPageTabsModifier<Tabs: View>: ViewModifier {
    let isActive: Bool
    let tabs: Tabs
    /// The home indicator's inset, which the tabs reach into.
    @State private var screenBottomInset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isActive {
                    tabs.padding(.bottom, PhoneDuo.statusPlatterInset - screenBottomInset)
                }
            }
            // Folding changes the screen, and with it the inset.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                screenBottomInset = PhoneDuo.windowBottomInset
            }
    }
}

private struct DuoStripBackButtonModifier: ViewModifier {
    @Environment(\.duoControlCorner) private var corner
    @Environment(\.duoStripBackHidden) private var backHidden
    @Environment(\.isPresented) private var isPresented
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.onDuo { duoBody($0) }
    }

    private func duoBody(_ content: some View) -> some View {
        let active = corner != nil && isPresented && !backHidden
        // Modifiers rather than branches, so a fold keeps the page's state.
        return content
            .navigationBarBackButtonHidden(active || backHidden)
            .background {
                if active { DuoSwipeBackEnabler().frame(width: 0, height: 0) }
            }
            .overlay {
                if active, let corner {
                    DuoStripButton(corner: corner, systemName: "chevron.left", accessibilityLabel: "Back") {
                        dismiss()
                    }
                }
            }
    }
}

/// Hiding a page's back button also turns off the edge swipe back. Keep the
/// swipe for pages whose back button moved into the Duo's strip.
private struct DuoSwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var previousDelegate: UIGestureRecognizerDelegate?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let swipe = navigationController?.interactivePopGestureRecognizer else { return }
            if swipe.delegate !== self {
                previousDelegate = swipe.delegate
                swipe.delegate = self
            }
            swipe.isEnabled = true
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let swipe = navigationController?.interactivePopGestureRecognizer,
                  swipe.delegate === self else { return }
            swipe.delegate = previousDelegate
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}
#endif
