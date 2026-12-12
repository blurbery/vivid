import SwiftUI

/// The signed-in user's requests, from Silo's own requests or Seerr, as the
/// same poster cards Search's Available to request shows. A card opens the
/// title's request page; pressing and holding a pending request offers to
/// cancel it.
struct MyRequestsView: View {
    @State private var model = MyRequestsModel()
    @State private var cancelTarget: MyMediaRequest?

    #if os(tvOS)
    /// Kept here so a reload keeps the last measured width.
    @State private var gridWidth: CGFloat = 1600
    #else
    /// The title whose request page this list has pushed.
    @State private var opened: OpenedTitle?

    private struct OpenedTitle: Hashable {
        let mediaType: RequestMediaType
        let tmdbId: Int
    }
    #endif

    var body: some View {
        content
            .vividBackground()
            .navigationTitle("My Requests")
            .vividNavigationTitleDisplayMode(.large)
            #if os(iOS)
            .refreshable { await model.load() }
            // Pushed here, not through the router, so the list opens a
            // title the same way from Search and from Settings.
            .navigationDestination(item: $opened) { title in
                RequestDetailView(mediaType: title.mediaType, tmdbId: title.tmdbId)
                    .duoStripBackButton()
            }
            #endif
            .task(id: MediaRequestsSource.identity) { await model.load() }
            .onChange(of: RequestsEventBus.shared.latest) { _, record in
                guard let record else { return }
                model.handleBroadcast(record)
            }
            .modifier(CancelRequestConfirmation(target: $cancelTarget) { item in
                Task { await model.cancel(item) }
            })
    }

    @ViewBuilder
    private var content: some View {
        if !model.requests.isEmpty {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: VividTheme.padding) {
                    if let message = model.actionMessage {
                        Text(message)
                            .font(.vividCaption)
                            .foregroundStyle(Color.vividSecondaryText)
                    } else if model.requests.contains(where: \.canCancel) {
                        Text(cancelHint)
                            .font(.vividCaption)
                            .foregroundStyle(Color.vividSecondaryText)
                    }
                    grid
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                #if os(iOS)
                .padding(.horizontal, VividTheme.padding)
                #else
                .padding(.horizontal, VividTheme.safePadding)
                #endif
                .padding(.top, VividTheme.smallPadding)
                .padding(.bottom, VividTheme.largePadding)
            }
        } else if let error = model.error {
            ErrorView(state: error, onRetry: { Task { await model.load() } })
        } else if !model.hasLoaded {
            LoadingView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                icon: "tray",
                title: "No requests yet",
                subtitle: "Movies and series you request appear here."
            )
        }
    }

    private var cancelHint: String {
        #if os(tvOS)
        String(localized: "Press and hold a pending request to cancel it.")
        #else
        String(localized: "Touch and hold a pending request to cancel it.")
        #endif
    }

    private func ribbon(for request: MediaRequest) -> RequestRibbonContent {
        RequestRibbonContent(
            label: MyRequestStatus(status: request.status, outcome: request.outcome).label,
            tint: RequestBadge.forRecord(status: request.status, outcome: request.outcome, reason: nil).tint
        )
    }

    #if os(tvOS)
    private let columnCount = VividTheme.Skyline.posterGridColumns
    private let columnSpacing: CGFloat = 40

    private var cardWidth: CGFloat {
        let gaps = columnSpacing * CGFloat(columnCount - 1)
        return max(1, (gridWidth - gaps) / CGFloat(columnCount))
    }

    /// Seven across, as Search's Available to request results are.
    private var grid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: columnSpacing), count: columnCount),
            alignment: .leading,
            spacing: 60
        ) {
            ForEach(model.requests) { item in
                RequestResultCard(
                    result: item.request.cardResult,
                    width: cardWidth,
                    ribbon: ribbon(for: item.request),
                    offersCancel: true,
                    onCancel: cancelAction(for: item)
                )
                .opacity(model.cancellingID == item.id ? 0.5 : 1)
                .onAppear { loadMore(after: item) }
            }
        }
        .padding(.vertical, 24)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            gridWidth = width
        }
        .focusSection()
    }
    #else
    private var cardWidth: CGFloat {
        VividTheme.posterCardWidth * UICustomizationPreferences.shared.cardPresentation.posterSize.scale
    }

    private var grid: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: cardWidth), spacing: 12, alignment: .top)],
            alignment: .leading,
            spacing: 16
        ) {
            ForEach(model.requests) { item in
                RequestResultCard(
                    result: item.request.cardResult,
                    ribbon: ribbon(for: item.request),
                    onSelect: {
                        opened = OpenedTitle(mediaType: item.request.mediaType, tmdbId: item.request.tmdbId)
                    },
                    offersCancel: true,
                    onCancel: cancelAction(for: item)
                )
                .opacity(model.cancellingID == item.id ? 0.5 : 1)
                .onAppear { loadMore(after: item) }
            }
        }
    }
    #endif

    /// Nil unless the request can still be cancelled, which leaves the
    /// card's menu empty.
    private func cancelAction(for item: MyMediaRequest) -> (() -> Void)? {
        guard item.canCancel, model.cancellingID == nil else { return nil }
        return { cancelTarget = item }
    }

    private func loadMore(after item: MyMediaRequest) {
        Task { await model.loadMoreIfNeeded(after: item) }
    }
}

/// Asks before a request is cancelled. Apple TV uses `tvSystemAlert`, as
/// Settings does: SwiftUI's own alerts there left the focused button's
/// label white on its white platter.
private struct CancelRequestConfirmation: ViewModifier {
    @Binding var target: MyMediaRequest?
    let confirm: (MyMediaRequest) -> Void

    private var isPresented: Binding<Bool> {
        Binding(get: { target != nil }, set: { if !$0 { target = nil } })
    }

    func body(content: Content) -> some View {
        #if os(tvOS)
        // The alert clears `target` before a button's action runs.
        let item = target
        content.tvSystemAlert(
            "Cancel Request?",
            isPresented: isPresented,
            message: "Your request for \(item?.request.title ?? "") will be withdrawn.",
            buttons: [
                .destructive("Cancel Request") { if let item { confirm(item) } },
                .cancel("Keep Request"),
            ]
        )
        #else
        content.confirmationDialog(
            "Cancel Request?", isPresented: isPresented, titleVisibility: .visible, presenting: target
        ) { item in
            Button("Cancel Request", role: .destructive) { confirm(item) }
            Button("Keep Request", role: .cancel) {}
        } message: { item in
            Text("Your request for \(item.request.title) will be withdrawn.")
        }
        #endif
    }
}
