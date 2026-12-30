import SwiftUI
#if os(iOS) || os(tvOS)
import UIKit
#endif

#if os(iOS)
extension View {
    /// Let a drag dismiss the keyboard even when all the results fit.
    /// The tap area includes the space below a short list.
    func dismissesSearchKeyboard(
        _ focus: FocusState<Bool>.Binding,
        restingBounce: ScrollBounceBehavior = .automatic
    ) -> some View {
        scrollBounceBehavior(focus.wrappedValue ? .always : restingBounce, axes: .vertical)
            .scrollDismissesKeyboard(.immediately)
            .onScrollPhaseChange { _, phase in
                // With a hardware keyboard, hiding the software keyboard
                // alone can leave the field editing.
                if phase == .interacting { focus.wrappedValue = false }
            }
            .contentShape(Rectangle())
            .onTapGesture { focus.wrappedValue = false }
    }
}

struct MobileSearchPage: View {
    @State private var searchRouter = AppRouter()
    @Namespace private var zoomNamespace
    @State private var blurRequest = 0
    @State private var isDismissing = false

    let safeAreaInsets: EdgeInsets
    /// Words to search for as the page opens; cleared once applied.
    @Binding var seededQuery: AppRouter.SearchRequest?
    let onDismiss: () -> Void
    @Environment(\.duoControlCorner) private var duoControlCorner
    /// The app's router, from the shell this page opens over.
    @Environment(AppRouter.self) private var appRouter

    var body: some View {
        MobileUtilityPage(safeAreaInsets: safeAreaInsets, ignoresKeyboardOnDuo: true, onDismiss: dismissPage) {
            NavigationStack(path: $searchRouter.path) {
                SearchView(blurRequest: blurRequest, seededQuery: $seededQuery)
                    // A pushed page shows its back button in the same
                    // corner instead.
                    .duoStripCloseButton("Close search", action: dismissPage)
                    .toolbar {
                        if duoControlCorner == nil {
                            MobileUtilityCloseToolbar(accessibilityLabel: "Close search", action: dismissPage)
                        }
                    }
                    .navigationDestination(for: Route.self) { route in
                        Group {
                            switch route {
                            case .requestDetail(let type, let id): RequestDetailView(mediaType: type, tmdbId: id)
                            case .myRequests: MyRequestsView()
                            // From Search's People row.
                            case .personDetail(let personId): PersonDetailView(personId: personId)
                            // From the collections, studios and networks row.
                            case .libraryCollection(let libraryId, let collectionId, let title, let kind):
                                LibraryCollectionDetailView(libraryId: libraryId, collectionId: collectionId, title: title, kind: kind)
                            case .studioNetwork(let brandId): PhoneStudioNetworkPage(brandId: brandId)
                            default: EmptyView()
                            }
                        }
                        .duoStripBackButton()
                    }
            }
            .environment(\.zoomNamespace, zoomNamespace)
            .modifier(ItemDetailPresentationModifier(router: searchRouter, zoomNamespace: zoomNamespace))
            .modifier(PlayerPresentationModifier(router: searchRouter))
            .environment(searchRouter)
        }
        // The pages inside the stack make room for the keyboard themselves.
        // Left to SwiftUI, the whole page also slides up with the keyboard on
        // the Duo's cover screen, taking the X up under the status icons.
        .onDuo { $0.ignoresSafeArea(.keyboard) }
        // A result from another saved profile switches the whole app, so
        // this page's own router needs a way back to the app's. The app's
        // knows this one so that a link opens in front of Search.
        .onAppear {
            searchRouter.appRouter = appRouter
            appRouter.searchRouter = searchRouter
        }
        .onChange(of: searchRouter.presentedPlayer?.id) { _, _ in
            PlaybackQueue.shared.presentationChanged()
        }
    }

    private func dismissPage() {
        guard !isDismissing else { return }
        isDismissing = true
        blurRequest &+= 1
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        onDismiss()
    }
}

struct MobileSettingsPage: View {
    let router: AppRouter
    let safeAreaInsets: EdgeInsets
    let onDismiss: () -> Void

    @State private var isOverviewVisible = false
    @Environment(\.duoControlCorner) private var duoControlCorner
    @Environment(\.duoSideStrip) private var duoSideStrip
    @State private var isFirstPageVisible = false
    /// The page open over the overview, or chosen in the iPhone Duo's
    /// sidebar. iPad keeps its own.
    @State private var path: [SettingsSplitSelection] = []
    @State private var duoSearch = ""
    @State private var duoUnsentReports = 0
    /// Counts choices in the Duo sidebar, so choosing the open page again resets it.
    @State private var duoChoice = 0

    /// The iPhone Duo opened flat and turned sideways: a glass list of the
    /// pages beside the page itself.
    private var duoTwoColumns: Bool { PhoneDuo.isDuo && duoSideStrip?.isInnerScreen == true }

    private var stackPath: Binding<[SettingsSplitSelection]> { $path.stackPath(besideSidebar: duoTwoColumns) }

    private func countDuoUnsentReports() async {
        duoUnsentReports = await Task.detached(priority: .utility) {
            AppHealthSendState.unsent(in: AppHealthStore.shared.reports()).count
        }.value
    }
    /// The sidebar's width with its margins.
    private static let duoSidebarInset: CGFloat = 12 + 296

    var body: some View {
        MobileUtilityPage(
            safeAreaInsets: safeAreaInsets,
            allowsPullToDismiss: isOverviewVisible || (duoTwoColumns && isFirstPageVisible),
            onDismiss: onDismiss
        ) {
            if UIDevice.current.userInterfaceIdiom == .pad {
                // iPad keeps its sidebar beside every page, so Settings
                // brings its own navigation stacks.
                SettingsView()
                    .onAppear { isOverviewVisible = true }
                    .onDisappear { isOverviewVisible = false }
                    .toggleStyle(SwitchToggleStyle(tint: .green))
                    .environment(\.settingsClose, onDismiss)
                    .modifier(MobileTopScrollEdgeModifier())
                    .environment(router)
            } else {
                NavigationStack(path: stackPath) {
                    SettingsView(path: stackPath, onFirstPageVisible: { isFirstPageVisible = $0 })
                        .onAppear { isOverviewVisible = true }
                        .onDisappear { isOverviewVisible = false }
                        .toggleStyle(SwitchToggleStyle(tint: .green))
                        .toolbar {
                            if duoControlCorner == nil {
                                MobileUtilityCloseToolbar(accessibilityLabel: "Close settings", action: onDismiss)
                            }
                        }
                        .duoStripCloseButton("Close settings", action: onDismiss)
                }
                // Choosing a page in the sidebar starts its side again
                // from that page's first screen. Folding, unfolding or
                // rotating keeps the stack, so a page that's open stays open.
                .id(duoChoice)
                .onChange(of: duoTwoColumns, initial: true) { $path.openFirstPage(besideSidebar: duoTwoColumns) }
                .environment(\.settingsClose, onDismiss)
                .environment(\.settingsContentInset, duoTwoColumns ? Self.duoSidebarInset : 0)
                .modifier(MobileTopScrollEdgeModifier())
                .toolbarBackground(.hidden, for: .navigationBar)
                .environment(router)
                // The sidebar sits over the stack, so it stays while pages
                // push and pop beside it. The strip's control is still the
                // stack's own: X on a page's first screen, Back after that.
                .overlay(alignment: .topLeading) {
                    if duoTwoColumns, let strip = duoSideStrip {
                        // The profiles stay in the strip under the control,
                        // whatever page is open.
                        PhoneSavedProfilesScreen.AccountCards(layout: .strip) { accountID in
                            $path.sidebarSelection.wrappedValue = accountID.map(SettingsSplitSelection.account) ?? .addProfile
                            duoChoice += 1
                        }
                        .frame(width: 2 * PhoneDuo.ControlCorner.centreFromEdge)
                        .padding(.top, strip.controlsTop + PhoneDuo.stripControlWidth + 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity,
                               alignment: strip.edge == .trailing ? .topTrailing : .topLeading)
                        .ignoresSafeArea()
                    }
                }
                .overlay(alignment: .topLeading) {
                    if duoTwoColumns {
                        SettingsSidebar(selection: $path.sidebarSelection, searchText: $duoSearch,
                                        unsentReports: duoUnsentReports, close: nil, profilesOnly: true,
                                        onChoose: { duoChoice += 1 })
                            .frame(width: 296)
                            .padding(.leading, 12)
                            .padding(.vertical, 12)
                        .task { await countDuoUnsentReports() }
                        .onReceive(NotificationCenter.default.publisher(for: AppHealthStore.didChange)) { _ in
                            Task { await countDuoUnsentReports() }
                        }
                    }
                }
            }
        }
    }
}

/// The slide Search and Settings open and close with.
///
/// On the iPhone Duo the page stays at rest, as far as layout can tell,
/// through the open and close slides. (A pull-down drag still moves it.)
/// There iOS lays a navigation bar out differently unless it stands
/// exactly where it rests: 14 points higher, with a 20-point wider trailing
/// margin. Any slide SwiftUI drives moves the bar's real position, so the
/// title and search field jumped as the slide ended. `MobilePageSlideHost`
/// keeps the page at rest and runs the slide as a Core Animation on its
/// layer, which changes only what's on screen. This transition tells it
/// when to slide out, and keeps the page alive until that has finished.
private struct MobilePageSlideTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .environment(\.mobilePageSlidesOut, phase == .didDisappear)
            // Something has to animate for the page to stay through the
            // removal; this changes nothing that's drawn.
            .modifier(MobilePageRemovalTimer(progress: phase.isIdentity ? 0 : 1))
    }
}

private struct MobilePageRemovalTimer: ViewModifier, Animatable {
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View { content }
}

extension AnyTransition {
    /// The slide Search and Settings open and close with: the usual move
    /// from the bottom, and on the iPhone Duo the layer slide above.
    static var mobilePageSlide: AnyTransition {
        PhoneDuo.isDuo ? AnyTransition(MobilePageSlideTransition()) : .move(edge: .bottom)
    }
}

private extension EnvironmentValues {
    /// Set by the slide transition once the page is being removed.
    @Entry var mobilePageSlidesOut = false
}

/// Holds a page in a view of its own at its resting position, and slides
/// that view's layer in when it joins the window and out when the page is
/// removed. The layer animation leaves the view's frame alone, so nothing
/// inside lays out again during the slide. iPhone Duo only.
private struct MobilePageSlideHost<Page: View>: UIViewControllerRepresentable {
    let page: Page

    func makeUIViewController(context: Context) -> MobilePageSlideController {
        MobilePageSlideController(rootView: rootView(context))
    }

    func updateUIViewController(_ controller: MobilePageSlideController, context: Context) {
        controller.host.rootView = rootView(context)
        if context.environment.mobilePageSlidesOut {
            controller.slideOut()
        } else {
            // The page was asked for again before its slide out finished.
            controller.slideBackIn()
        }
    }

    /// A hosting controller starts a fresh environment, so the page gets
    /// this one: the routers, the Duo's strip and corner, and the rest.
    private func rootView(_ context: Context) -> AnyView {
        AnyView(page.environment(\.self, context.environment))
    }
}

private final class MobilePageSlideController: UIViewController {
    /// The same timing as the animation the shell opens and closes with.
    private static let duration: CFTimeInterval = 0.34

    let host: UIHostingController<AnyView>
    private let slideView = SlideView()
    private var isSlidingOut = false

    init(rootView: AnyView) {
        host = UIHostingController(rootView: rootView)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        slideView.frame = view.bounds
        slideView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        slideView.onJoinWindow = { [weak self] in self?.slideIn() }
        view.addSubview(slideView)
        addChild(host)
        host.view.backgroundColor = .clear
        host.view.frame = slideView.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        slideView.addSubview(host.view)
        host.didMove(toParent: self)
    }

    private var travel: CGFloat {
        view.window?.bounds.height ?? view.bounds.height
    }

    private func slide(from start: CGFloat, to end: CGFloat) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "transform.translation.y")
        animation.fromValue = start
        animation.toValue = end
        animation.duration = Self.duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        return animation
    }

    private func slideIn() {
        let animation = slide(from: travel, to: 0)
        // Below the screen from the first frame, before the animation starts.
        animation.fillMode = .backwards
        slideView.layer.add(animation, forKey: "slide")
    }

    func slideOut() {
        guard !isSlidingOut else { return }
        isSlidingOut = true
        // From wherever an unfinished slide in has reached.
        let start = slideView.layer.presentation()?.affineTransform().ty ?? 0
        let animation = slide(from: start, to: travel)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        slideView.layer.add(animation, forKey: "slide")
    }

    /// Undoes a slide out that was reversed part-way, when the page is opened
    /// again before it has gone. Without this the page would stay off screen
    /// under the finished slide out, with the tabs behind it disabled.
    func slideBackIn() {
        guard isSlidingOut else { return }
        isSlidingOut = false
        let start = slideView.layer.presentation()?.affineTransform().ty ?? travel
        // Replaces the slide out, and leaves the layer at rest when it ends.
        slideView.layer.add(slide(from: start, to: 0), forKey: "slide")
    }

    private final class SlideView: UIView {
        var onJoinWindow: (() -> Void)?
        private var hasJoined = false

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, !hasJoined else { return }
            hasJoined = true
            onJoinWindow?()
        }
    }
}

private struct MobileUtilityPage<Content: View>: View {
    private let safeAreaInsets: EdgeInsets
    private let allowsPullToDismiss: Bool
    private let ignoresKeyboardOnDuo: Bool
    private let onDismiss: () -> Void
    private let content: Content

    init(
        safeAreaInsets: EdgeInsets,
        allowsPullToDismiss: Bool = true,
        ignoresKeyboardOnDuo: Bool = false,
        onDismiss: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.allowsPullToDismiss = allowsPullToDismiss
        self.ignoresKeyboardOnDuo = ignoresKeyboardOnDuo
        self.safeAreaInsets = safeAreaInsets
        self.onDismiss = onDismiss
        self.content = content()
    }

    var body: some View {
        if PhoneDuo.isDuo {
            // The hosted page fills the window and reads its safe areas
            // from it, so it needs no insets handed down.
            MobilePageSlideHost(page: MobileUtilityPageBody(
                safeAreaInsets: nil,
                allowsPullToDismiss: allowsPullToDismiss,
                ignoresKeyboard: ignoresKeyboardOnDuo,
                onDismiss: onDismiss,
                content: content
            ))
            .ignoresSafeArea()
        } else {
            MobileUtilityPageBody(
                safeAreaInsets: safeAreaInsets,
                allowsPullToDismiss: allowsPullToDismiss,
                ignoresKeyboard: false,
                onDismiss: onDismiss,
                content: content
            )
        }
    }
}

private struct MobileUtilityPageBody<Content: View>: View {
    @State private var dragOffset: CGFloat = 0

    /// The insets the page keeps clear, or nil to use the safe areas of the
    /// view it's in.
    let safeAreaInsets: EdgeInsets?
    let allowsPullToDismiss: Bool
    let ignoresKeyboard: Bool
    let onDismiss: () -> Void
    let content: Content

    var body: some View {
        content
            .safeAreaPadding(safeAreaInsets ?? EdgeInsets())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea(edges: safeAreaInsets == nil ? .all : []))
            .ignoresSafeArea(.container, edges: safeAreaInsets == nil ? [] : .all)
            .ignoresSafeArea(.keyboard, edges: ignoresKeyboard ? .all : [])
            .compositingGroup()
            .offset(y: dragOffset)
            .simultaneousGesture(dismissGesture, including: allowsPullToDismiss ? .all : .subviews)
            .onChange(of: allowsPullToDismiss) { _, _ in dragOffset = 0 }
            .preferredColorScheme(.dark)
            .progressViewStyle(VividLoadingProgressStyle())
    }

    /// A pull down from the top 120 points follows the finger, and closes the
    /// page once it travels 110 points, or 60 with a flick heading past 220.
    private var dismissGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { value in
                guard allowsPullToDismiss, Self.isDownwardPull(value) else { return }
                dragOffset = value.translation.height
            }
            .onEnded { value in
                let distance = value.translation.height
                let shouldDismiss = allowsPullToDismiss && Self.isDownwardPull(value)
                    && (distance >= 110 || (distance >= 60 && value.predictedEndTranslation.height >= 220))
                if shouldDismiss {
                    onDismiss()
                } else {
                    withAnimation(.snappy(duration: 0.24)) {
                        dragOffset = 0
                    }
                }
            }
    }

    private static func isDownwardPull(_ value: DragGesture.Value) -> Bool {
        value.startLocation.y <= 120 && value.translation.height > abs(value.translation.width)
    }
}

private struct MobileUtilityCloseToolbar: ToolbarContent {
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            closeItem.sharedBackgroundVisibility(.hidden)
        } else {
            closeItem
        }
    }

    private var closeItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            MobileUtilityCloseButton(accessibilityLabel: accessibilityLabel, action: action)
        }
    }
}

private struct MobileUtilityCloseButton: View {
    let accessibilityLabel: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .vividGlass(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .plainOrDuoPressButtonStyle()
        .accessibilityLabel(accessibilityLabel)
    }
}
#endif
