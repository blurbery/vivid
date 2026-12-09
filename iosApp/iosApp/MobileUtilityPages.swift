import SwiftUI
#if os(iOS) || os(tvOS)
import UIKit
#endif

#if os(iOS)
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
        MobileUtilityPage(safeAreaInsets: safeAreaInsets, onDismiss: dismissPage) {
            NavigationStack(path: $searchRouter.path) {
                SearchView(blurRequest: blurRequest, seededQuery: $seededQuery)
                    .toolbar {
                        if duoControlCorner == nil {
                            MobileUtilityCloseToolbar(accessibilityLabel: "Close search", action: dismissPage)
                        }
                    }
                    .navigationDestination(for: Route.self) { route in
                        Group {
                            switch route {
                            case .requestDetail(let type, let id): RequestDetailView(mediaType: type, tmdbId: id)
                            default: EmptyView()
                            }
                        }
                        .duoStripBackButton()
                    }
            }
            // Over the whole stack, not the page: on the Duo's inner screen
            // in portrait the X sits on the search bar's line, and while the
            // field is being edited the search bar keeps every touch across
            // its width, so an X under the navigation bar never gets the tap.
            // A pushed page shows its back button in the same corner instead.
            .overlay {
                if let duoControlCorner, searchRouter.path.isEmpty {
                    DuoStripButton(corner: duoControlCorner, systemName: "xmark", accessibilityLabel: "Close search", action: dismissPage)
                }
            }
            .environment(\.zoomNamespace, zoomNamespace)
            .modifier(ItemDetailPresentationModifier(router: searchRouter, zoomNamespace: zoomNamespace))
            .modifier(PlayerPresentationModifier(router: searchRouter))
            .environment(searchRouter)
        }
        // The pages inside the stack make room for the keyboard themselves.
        // Left to SwiftUI, the whole page also slides up with the keyboard on
        // the Duo's cover screen, taking the X above up under the status icons.
        .onDuo { $0.ignoresSafeArea(.keyboard) }
        // A result from another saved profile switches the whole app, so
        // this page's own router needs a way back to the app's.
        .onAppear { searchRouter.appRouter = appRouter }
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

    var body: some View {
        MobileUtilityPage(safeAreaInsets: safeAreaInsets, allowsPullToDismiss: isOverviewVisible, onDismiss: onDismiss) {
            NavigationStack {
                SettingsView()
                    .onAppear { isOverviewVisible = true }
                    .onDisappear { isOverviewVisible = false }
                    .toggleStyle(SwitchToggleStyle(tint: .green))
                    .toolbar {
                        if duoControlCorner == nil {
                            MobileUtilityCloseToolbar(accessibilityLabel: "Close settings", action: onDismiss)
                        }
                    }
                    .overlay {
                        if let duoControlCorner {
                            DuoStripButton(corner: duoControlCorner, systemName: "xmark", accessibilityLabel: "Close settings", action: onDismiss)
                        }
                    }
            }
            .modifier(MobileTopScrollEdgeModifier())
            .toolbarBackground(.hidden, for: .navigationBar)
            .environment(router)
        }
    }
}

private struct MobileUtilityPage<Content: View>: View {
    @State private var dragOffset: CGFloat = 0

    private let safeAreaInsets: EdgeInsets
    private let allowsPullToDismiss: Bool
    private let onDismiss: () -> Void
    private let content: Content

    init(safeAreaInsets: EdgeInsets, allowsPullToDismiss: Bool = true, onDismiss: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.allowsPullToDismiss = allowsPullToDismiss
        self.safeAreaInsets = safeAreaInsets
        self.onDismiss = onDismiss
        self.content = content()
    }

    var body: some View {
        content
            .safeAreaPadding(safeAreaInsets)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            .ignoresSafeArea(.container)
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
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}
#endif
