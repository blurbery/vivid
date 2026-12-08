import SwiftUI
#if os(iOS)
import UIKit
#endif

enum VividNavigationTitleDisplayMode {
    case inline
    case large
}

/// Navigation, list, search and alert helpers for both apps. The navigation
/// bar and status bar helpers only change iPhone and iPad and leave Apple TV
/// views as they are. The list style and search field apply on Apple TV too
/// (noted on each), and the resume alert is the same everywhere.
extension View {
    func vividNavigationTitleDisplayMode(_ mode: VividNavigationTitleDisplayMode) -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(mode == .large ? .large : .inline)
        #else
        self
        #endif
    }

    func vividScrollContentBackgroundHidden() -> some View {
        #if os(iOS)
        scrollContentBackground(.hidden)
        #else
        self
        #endif
    }

    func vividStatusBarHidden() -> some View {
        #if os(iOS)
        statusBarHidden(true)
        #else
        self
        #endif
    }

    func vividToolbarColorSchemeDark() -> some View {
        #if os(iOS)
        toolbarColorScheme(.dark, for: .navigationBar)
        #else
        self
        #endif
    }

    func vividNavigationBarSurfaceBackground() -> some View {
        #if os(iOS)
        toolbarBackground(Color.vividSurface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        #else
        self
        #endif
    }

    func vividNavigationBarBackgroundHidden() -> some View {
        #if os(iOS)
        toolbarBackground(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    /// Inset grouped on iPhone and iPad, plain on Apple TV.
    func vividGroupedListStyle() -> some View {
        #if os(iOS)
        listStyle(.insetGrouped)
        #else
        listStyle(.plain)
        #endif
    }

    /// A search field that stays visible under the title. On iPhone and iPad
    /// it has no Cancel button and doesn't dim the page while searching. On
    /// Apple TV it's the standard search field with the same prompt.
    /// `trailingInset` ends the iPhone and iPad field that far from the
    /// trailing edge instead of at the usual margin.
    func vividSearchable(text: Binding<String>, prompt: String, trailingInset: CGFloat = 0) -> some View {
        #if os(iOS)
        searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
            .searchPresentationToolbarBehavior(.avoidHidingContent)
            .background {
                SearchControllerTuner(trailingInset: trailingInset)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            }
        #else
        searchable(text: text, prompt: prompt)
        #endif
    }

    func vividResumePlaybackAlert(
        isPresented: Binding<Bool>,
        stoppedAt timestamp: String,
        onResume: @escaping () -> Void,
        onRestart: @escaping () -> Void
    ) -> some View {
        alert("Continue Watching?", isPresented: isPresented) {
            Button("Resume", action: onResume)
            Button("Play from Beginning", action: onRestart)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You stopped at \(timestamp).")
        }
    }
}

#if os(iOS)
/// Hides the soft edge iOS 26 draws under the navigation bar.
struct MobileTopScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

/// Finds the search controller `searchable` installed for this screen and
/// keeps its Cancel button and background dimming off.
private struct SearchControllerTuner: UIViewRepresentable {
    let trailingInset: CGFloat

    func makeUIView(context: Context) -> SearchControllerTunerView {
        let view = SearchControllerTunerView()
        view.trailingInset = trailingInset
        return view
    }

    func updateUIView(_ view: SearchControllerTunerView, context: Context) {
        guard view.trailingInset != trailingInset else { return }
        view.trailingInset = trailingInset
        view.applyTrailingInset()
    }
}

private final class SearchControllerTunerView: UIView {
    var trailingInset: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        // The search controller is attached after the view joins the window.
        DispatchQueue.main.async { [weak self] in
            self?.tuneSearchController()
        }
    }

    private func tuneSearchController() {
        guard let owner = searchOwner, let search = owner.navigationItem.searchController else { return }
        owner.definesPresentationContext = true
        owner.navigationController?.definesPresentationContext = true
        search.obscuresBackgroundDuringPresentation = false
        search.automaticallyShowsCancelButton = false
        search.searchBar.setShowsCancelButton(false, animated: false)
        applyTrailingInset()
    }

    /// The bar's own trailing margin, kept while an inset replaces it.
    private var usualTrailingMargin: CGFloat?

    /// Ends the field `trailingInset` from the trailing edge, and puts the
    /// usual margin back when the inset returns to 0. Without an inset the
    /// bar is never touched. The field follows the navigation bar's margins,
    /// not the search bar's own.
    func applyTrailingInset() {
        guard let bar = searchOwner?.navigationController?.navigationBar else { return }
        var margins = bar.directionalLayoutMargins
        if trailingInset > 0 {
            if usualTrailingMargin == nil { usualTrailingMargin = margins.trailing }
            margins.trailing = trailingInset
        } else if let usual = usualTrailingMargin {
            margins.trailing = usual
            usualTrailingMargin = nil
        } else {
            return
        }
        bar.directionalLayoutMargins = margins
        bar.setNeedsLayout()
    }

    /// The nearest view controller above this view that has a search controller.
    private var searchOwner: UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController, controller.navigationItem.searchController != nil {
                return controller
            }
            responder = current.next
        }
        return nil
    }
}
#endif

#if os(tvOS)
extension View {
    /// Prefers default focus in `namespace` when asked. Without a namespace
    /// the view is left as it is.
    @ViewBuilder
    func applyDefaultFocusIfNeeded(_ isPreferred: Bool, namespace: Namespace.ID?) -> some View {
        if let namespace {
            prefersDefaultFocus(isPreferred, in: namespace)
        } else {
            self
        }
    }
}
#endif
