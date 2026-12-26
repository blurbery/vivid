#if os(iOS)
import SwiftUI
import UIKit

/// An X or back button on the iPhone Duo: a 50-point glass circle.
/// `DuoNavigationCornerButton` stands it where iOS stands a navigation
/// bar's back button: in the side strip under the status icons on the cover
/// and in landscape, in the top leading corner in portrait.
struct DuoStripButtonFace: View {
    let systemName: String
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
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

    /// Moves a pushed page's back button to the iPhone Duo's control
    /// corner. Does nothing on a stack's first page or off the Duo.
    func duoStripBackButton() -> some View {
        modifier(DuoStripBackButtonModifier())
    }

    /// Shows an X in the iPhone Duo's control corner while this page, the
    /// first of its navigation stack, is the one on screen. Does nothing off
    /// the Duo.
    func duoStripCloseButton(
        _ accessibilityLabel: LocalizedStringKey,
        isShown: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        modifier(DuoStripExtraButtonModifier(
            slot: 0, systemName: "xmark", accessibilityLabel: accessibilityLabel, isShown: isShown, action: action
        ))
    }

    /// Shows a shortcut next to this page's X or back button on the iPhone
    /// Duo while the page is the one on screen: under it in the side strip,
    /// and beside it in portrait. Does nothing off the Duo.
    func duoStripShortcutButton(
        systemName: String,
        accessibilityLabel: LocalizedStringKey,
        isShown: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        modifier(DuoStripExtraButtonModifier(
            slot: 1, systemName: systemName, accessibilityLabel: accessibilityLabel, isShown: isShown, action: action
        ))
    }

    /// On the iPhone Duo, replaces this page's navigation bar with `header`,
    /// centred on the whole screen on the Duo's header line. Call it inside
    /// `onDuo`.
    func duoPageHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> some View {
        modifier(DuoPageHeaderModifier(header: header()))
    }

    /// For a scroll view on a page with a `duoPageHeader`: its content
    /// starts `spacing` under the header, and fades out as it scrolls up
    /// behind it. Call it inside `onDuo`.
    func duoHeaderScrollContent(spacing: CGFloat = 16) -> some View {
        modifier(DuoHeaderScrollModifier(spacing: spacing))
    }

    /// On the Duo's inner screen, centres this view on the whole screen
    /// rather than beside the side strip, by keeping the strip's width clear
    /// on the far side too. For a view that fills the width beside the
    /// strip. On the cover the view stays beside the strip.
    func duoCentredOnScreen(_ strip: PhoneDuo.SideStrip?) -> some View {
        padding(
            strip?.edge == .trailing ? .leading : .trailing,
            strip?.centresOnScreen == true ? strip?.width ?? 0 : 0
        )
    }

    /// Give the native refresh control the full cover width. Only the
    /// scroll content keeps the margin for the status strip.
    func duoRefreshLayout() -> some View {
        onDuo { $0.modifier(DuoRefreshLayout()) }
    }
}

private struct DuoRefreshLayout: ViewModifier {
    @Environment(\.duoSideStrip) private var strip

    func body(content: Content) -> some View {
        let edge: Edge.Set = strip?.isInnerScreen == false
            ? (strip?.edge == .leading ? .leading : .trailing) : []
        content
            .contentMargins(edge, strip?.width, for: .scrollContent)
            .ignoresSafeArea(.container, edges: edge)
    }
}

private struct DuoPageHeaderModifier<Header: View>: ViewModifier {
    let header: Header
    @Environment(\.duoSideStrip) private var strip

    func body(content: Content) -> some View {
        let line = PhoneDuo.headerLine(strip: strip)
        content
            .toolbar(.hidden, for: .navigationBar)
            .overlay {
                // Fills the window and measures from its edges, so the
                // header can be centred on the screen, not beside the strip.
                header
                    .frame(maxWidth: PhoneDuo.HeaderLine.maxWidth)
                    .frame(height: PhoneDuo.HeaderLine.height)
                    .padding(.leading, line.leadingInset)
                    .padding(.trailing, line.trailingInset)
                    .padding(.top, PhoneDuo.HeaderLine.top)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .ignoresSafeArea()
            }
    }
}

private struct DuoHeaderScrollModifier: ViewModifier {
    let spacing: CGFloat

    func body(content: Content) -> some View {
        let contentTop = PhoneDuo.HeaderLine.bottom + spacing
        content
            .contentMargins(.top, contentTop, for: .scrollContent)
            .ignoresSafeArea(.container, edges: .top)
            // Nothing shows behind the header, and content fades in from
            // its bottom edge to where it starts.
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .clear, location: (PhoneDuo.HeaderLine.bottom - 6) / contentTop),
                            .init(color: .black, location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: contentTop)
                    Color.black
                }
                .ignoresSafeArea()
            }
    }
}

private struct DuoBottomPageTabsModifier<Tabs: View>: ViewModifier {
    let isActive: Bool
    let tabs: Tabs
    /// The home indicator's inset, which the tabs reach into.
    @State private var screenBottomInset: CGFloat = 0
    /// While the keyboard is up the tabs stand just above it instead.
    @State private var keyboardShown = false

    private var gapAboveKeyboard: CGFloat { 8 }

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isActive {
                    tabs.padding(
                        .bottom,
                        keyboardShown ? gapAboveKeyboard : PhoneDuo.statusPlatterInset - screenBottomInset
                    )
                }
            }
            // Folding changes the screen, and with it the inset. The
            // keyboard adds to the view's inset but never to the window's.
            .onGeometryChange(for: DuoBottomPageTabsFrame.self) {
                DuoBottomPageTabsFrame(size: $0.size, bottomInset: $0.safeAreaInsets.bottom)
            } action: { frame in
                screenBottomInset = PhoneDuo.windowBottomInset
                keyboardShown = frame.bottomInset > screenBottomInset + 1
            }
    }
}

private struct DuoBottomPageTabsFrame: Equatable {
    let size: CGSize
    let bottomInset: CGFloat
}

private struct DuoStripBackButtonModifier: ViewModifier {
    @Environment(\.duoControlCorner) private var corner
    @Environment(\.duoStripBackHidden) private var backHidden
    @Environment(\.isPresented) private var isPresented

    func body(content: Content) -> some View {
        content.onDuo { duoBody($0) }
    }

    private func duoBody(_ content: some View) -> some View {
        let active = corner != nil && isPresented && !backHidden
        // Modifiers rather than branches, so a fold keeps the page's state.
        return content
            .navigationBarBackButtonHidden(active || backHidden)
            .background {
                if active, let corner {
                    VividSwipeBackEnabler().frame(width: 0, height: 0)
                    DuoNavigationCornerButton(
                        corner: corner,
                        top: corner.top,
                        slot: 0,
                        systemName: "chevron.left",
                        accessibilityLabel: "Back",
                        action: nil
                    )
                    .frame(width: 0, height: 0)
                }
            }
    }
}

private struct DuoStripExtraButtonModifier: ViewModifier {
    let slot: Int
    let systemName: String
    let accessibilityLabel: LocalizedStringKey
    let isShown: Bool
    let action: () -> Void
    @Environment(\.duoControlCorner) private var corner

    func body(content: Content) -> some View {
        content.background {
            if isShown, let corner {
                DuoNavigationCornerButton(
                    corner: corner,
                    top: corner.top,
                    slot: slot,
                    systemName: systemName,
                    accessibilityLabel: accessibilityLabel,
                    action: action
                )
                .frame(width: 0, height: 0)
            }
        }
    }
}

/// Stands a page's X or back button in its navigation controller's view,
/// above the navigation bar, for as long as the page is the one on screen.
/// Drawn in the page itself the button sat under the bar, and a bar that
/// reached down over it, such as one with a large title, took its taps.
private struct DuoNavigationCornerButton: UIViewControllerRepresentable {
    let corner: PhoneDuo.ControlCorner
    /// From the top of the screen to the top of the corner's first button.
    let top: CGFloat
    /// 0 for the X or back button. A later button stands under the one
    /// before it in the side strip, and beside it in portrait.
    let slot: Int
    let systemName: String
    let accessibilityLabel: LocalizedStringKey
    /// Nil goes back a page.
    let action: (() -> Void)?

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        let leftToRight = context.environment.layoutDirection == .leftToRight
        let step = CGFloat(slot) * (PhoneDuo.stripControlWidth + PhoneDuo.ControlCorner.buttonSpacing)
        controller.onRight = (corner.edge == .trailing) == leftToRight
        controller.inset = corner.inset + (corner.followsStatusArea ? 0 : step)
        controller.top = top + (corner.followsStatusArea ? step : 0)
        controller.action = action
        controller.button.rootView = AnyView(
            DuoStripButtonFace(systemName: systemName, accessibilityLabel: accessibilityLabel) { [weak controller] in
                controller?.act()
            }
        )
        controller.place()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.retire()
    }

    final class Controller: UIViewController {
        let button: UIHostingController<AnyView> = {
            let button = UIHostingController(rootView: AnyView(EmptyView()))
            // The button measures from the screen's edges itself.
            button.safeAreaRegions = []
            button.view.backgroundColor = .clear
            button.overrideUserInterfaceStyle = .dark
            return button
        }()
        var onRight = true
        var inset: CGFloat = 0
        var top: CGFloat = 0
        var action: (() -> Void)?
        private var isOnScreen = false
        private var isRetired = false

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isOnScreen = true
            place()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            isOnScreen = true
            place()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isOnScreen = false
            remove()
        }

        func act() {
            if let action {
                action()
            } else {
                navigationController?.popViewController(animated: true)
            }
        }

        /// Adds the button over the navigation bar if this page is showing,
        /// and puts it in its corner.
        func place() {
            guard isOnScreen, !isRetired, let container = navigationController?.view, let face = button.view else {
                return
            }
            let side = PhoneDuo.stripControlWidth
            // The navigation controller fills the window on the Duo; this
            // measures from the window in case one ever doesn't.
            let origin = container.window.map { container.convert(CGPoint.zero, to: $0) } ?? .zero
            let screenWidth = container.window?.bounds.width ?? container.bounds.width
            let x = onRight ? screenWidth - inset - side / 2 : inset - side / 2
            let frame = CGRect(x: x - origin.x, y: top - origin.y, width: side, height: side)
            face.autoresizingMask = onRight ? .flexibleLeftMargin : .flexibleRightMargin
            if face.superview !== container {
                face.frame = frame
                face.alpha = 0
                container.addSubview(face)
                UIView.animate(withDuration: 0.2) { face.alpha = 1 }
                // A navigation bar that comes out of hiding is put back
                // above everything else, so the button follows it up.
                // After the change has been made, not during it.
                order = container.layer.observe(\.sublayers) { [weak self] _, _ in
                    Task { @MainActor [weak self] in self?.keepInFront() }
                }
            } else {
                keepInFront()
                if face.frame != frame { face.frame = frame }
            }
        }

        private var order: NSKeyValueObservation?

        /// Moves the button above the navigation bar when the bar, or the
        /// view that holds it, has been put over it. Each of a page's
        /// buttons checks the bar, not which view is last, so two of them
        /// never leave one behind or take turns. If UIKit keeps putting the
        /// bar back on top, the button gives up after a few moves rather
        /// than going round for ever.
        private func keepInFront() {
            guard let face = button.viewIfLoaded, let container = face.superview,
                  let bar = navigationController?.navigationBar else { return }
            let subviews = container.subviews
            guard let own = subviews.firstIndex(of: face),
                  let barIndex = subviews.lastIndex(where: { bar.isDescendant(of: $0) }),
                  own < barIndex else { return }
            let now = Date()
            if now.timeIntervalSince(movesStarted) > 1 {
                movesStarted = now
                moves = 0
            }
            guard moves < 4 else { return }
            moves += 1
            container.bringSubviewToFront(face)
        }

        private var movesStarted = Date.distantPast
        private var moves = 0

        func remove() {
            order = nil
            button.viewIfLoaded?.removeFromSuperview()
        }

        /// SwiftUI has let go of this button. A fold while its page is
        /// covered can leave the controller in the page until the page
        /// comes back, and it must not put its button up again then.
        func retire() {
            isRetired = true
            remove()
        }
    }
}

/// Hiding a page's back button also turns off the edge swipe back. Keep the
/// swipe when the Duo strip or detail controls supply Back.
struct VividSwipeBackEnabler: UIViewControllerRepresentable {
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
