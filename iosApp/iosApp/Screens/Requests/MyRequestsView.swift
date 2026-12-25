import SwiftUI

/// The signed-in user's requests, from Silo's own requests or Seerr, as the
/// same poster cards Search's Available to request shows. A card opens the
/// title's request page; pressing and holding a pending request offers to
/// cancel it.
struct MyRequestsView: View {
    @State private var model = MyRequestsModel()
    /// The request whose cancel confirmation is showing, with the account
    /// and request source it was chosen under.
    @State private var cancelTarget: MyRequestsModel.CancelTarget?
    /// The cards on screen, so a reloaded list whose last card never left
    /// the screen still asks for its next page.
    @State private var visibleIDs: Set<String> = []

    #if os(tvOS)
    /// Kept here so a reload keeps the last measured width.
    @State private var gridWidth: CGFloat = 1760
    #else
    /// The title whose request page this list has pushed.
    @State private var opened: OpenedTitle?
    @Environment(\.duoSideStrip) private var duoSideStrip
    /// The grid's width, which decides the Duo's columns.
    @State private var duoGridWidth: CGFloat = 0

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
            // The Duo has no navigation bar here: the title stands on the
            // bar's line, centred on the whole screen.
            .onDuo { $0.duoPageHeader { duoTitle } }
            .refreshable { await model.load() }
            // Pushed here, not through the router, so the list opens a
            // title the same way from Search and from Settings.
            .navigationDestination(item: $opened) { title in
                RequestDetailView(mediaType: title.mediaType, tmdbId: title.tmdbId)
                    .duoStripBackButton()
                    // Clear of the Duo's Settings sidebar when opened from Settings.
                    .settingsBesideSidebar()
            }
            #endif
            .task(id: MediaRequestsSource.identity) { await model.load() }
            .onChange(of: RequestsEventBus.shared.latest) { _, record in
                guard let record else { return }
                model.handleBroadcast(record)
            }
            // A confirmation never outlives the account, profile or request
            // source it was opened under; the model refuses it as well.
            .onChange(of: MediaRequestsSource.identity) { cancelTarget = nil }
            .onChange(of: model.listRevision) {
                if let target = cancelTarget, !model.isCurrent(target) { cancelTarget = nil }
                if let last = model.requests.last, visibleIDs.contains(last.id) { loadMore(after: last) }
            }
            .modifier(CancelRequestConfirmation(target: $cancelTarget) { target in
                Task { await model.cancel(target) }
            })
    }

    @ViewBuilder
    private var content: some View {
        if !model.requests.isEmpty {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: VividTheme.padding) {
                    #if os(tvOS)
                    if let message = model.actionMessage {
                        TVSettingsFooter(message)
                    } else if model.requests.contains(where: \.canCancel) {
                        TVSettingsFooter(cancelHint)
                    }
                    #else
                    if let message = model.actionMessage {
                        Text(message)
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividSecondaryText)
                    } else if model.requests.contains(where: \.canCancel) {
                        Text(cancelHint)
                            .vividFont(.caption)
                            .foregroundStyle(Color.vividSecondaryText)
                    }
                    #endif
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
            #if os(iOS)
            .duoRefreshLayout()
            .onDuo { $0.duoHeaderScrollContent(spacing: 8) }
            #else
            // Owns its side insets itself, like the library page.
            .ignoresSafeArea(edges: .horizontal)
            #endif
        } else if let error = model.error {
            centredOnScreen(ErrorView(state: error, onRetry: { Task { await model.load() } }))
        } else if !model.hasLoaded {
            #if os(iOS)
            MobilePageLoadingDots()
            #else
            // Focusable, as the empty page is: Back needs something in focus.
            LoadingView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .focusable()
                .focusEffectDisabled()
            #endif
        } else {
            #if os(tvOS)
            TVSettingsGroup {
                TVSettingsValueLabel(title: Text("No requests yet"),
                                     subtitle: Text("Movies and series you request appear here."))
                    .padding(.horizontal, 30)
                    .padding(.vertical, 21)
                    .accessibilityElement(children: .combine)
            }
            .focusable()
            .focusEffectDisabled()
            .frame(maxWidth: 1200)
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, 22)
            #else
            centredOnScreen(EmptyStateView(
                icon: "tray",
                title: "No requests yet",
                subtitle: "Movies and series you request appear here."
            ))
            #endif
        }
    }

    /// On the iPhone Duo's inner screen a message that fills the page is
    /// centred on the whole screen, not beside the side strip. Elsewhere
    /// it's unchanged.
    private func centredOnScreen(_ view: some View) -> some View {
        #if os(iOS)
        view.onDuo {
            $0.ignoresSafeArea(.container, edges: duoSideStrip?.centresOnScreen == true ? .horizontal : [])
        }
        #else
        view
        #endif
    }

    #if os(iOS)
    private var duoTitle: some View {
        Text("My Requests")
            .vividFont(size: 20, weight: .bold)
            .foregroundStyle(Color.vividOnSurface)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .accessibilityAddTraits(.isHeader)
    }
    #endif

    private var cancelHint: String {
        #if os(tvOS)
        String(localized: "Press and hold a pending request to cancel it.")
        #else
        String(localized: "Touch and hold a pending request to cancel it.")
        #endif
    }

    private func ribbon(for request: MediaRequest) -> RequestRibbonContent {
        RequestRibbonContent(
            label: MyRequestStatus(status: request.shownStatus, outcome: request.outcome).label,
            tint: RequestBadge.forRecord(status: request.shownStatus, outcome: request.outcome, reason: nil).tint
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
                .onAppear {
                    visibleIDs.insert(item.id)
                    loadMore(after: item)
                }
                .onDisappear { visibleIDs.remove(item.id) }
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

    /// On the iPhone Duo the cards fill the same columns as Search's
    /// results and the library's grids: three on the cover, four on the
    /// inner screen in portrait and six in landscape.
    private var duoColumns: Int { AdaptiveColumns.duoPosterCount(containerWidth: duoGridWidth) }

    private var gridColumns: [GridItem] {
        guard PhoneDuo.isDuo, duoGridWidth > 0 else {
            return [GridItem(.adaptive(minimum: cardWidth), spacing: 12, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: duoColumns)
    }

    private var grid: some View {
        LazyVGrid(
            columns: gridColumns,
            alignment: .leading,
            spacing: 16
        ) {
            ForEach(model.requests) { item in
                RequestResultCard(
                    result: item.request.cardResult,
                    width: PhoneDuo.isDuo && duoGridWidth > 0
                        ? AdaptiveColumns.duoPosterWidth(containerWidth: duoGridWidth) : nil,
                    ribbon: ribbon(for: item.request),
                    onSelect: {
                        opened = OpenedTitle(mediaType: item.request.mediaType, tmdbId: item.request.tmdbId)
                    },
                    offersCancel: true,
                    onCancel: cancelAction(for: item)
                )
                .opacity(model.cancellingID == item.id ? 0.5 : 1)
                .onAppear {
                    visibleIDs.insert(item.id)
                    loadMore(after: item)
                }
                .onDisappear { visibleIDs.remove(item.id) }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { duoGridWidth = $0 }
    }
    #endif

    /// Nil unless the request can still be cancelled, which leaves the
    /// card's menu empty.
    private func cancelAction(for item: MyMediaRequest) -> (() -> Void)? {
        guard item.canCancel, model.cancellingID == nil else { return nil }
        return { cancelTarget = model.cancelTarget(for: item) }
    }

    private func loadMore(after item: MyMediaRequest) {
        Task { await model.loadMoreIfNeeded(after: item) }
    }
}

/// Asks before a request is cancelled. Apple TV uses `tvSystemAlert`, as
/// Settings does: SwiftUI's own alerts there left the focused button's
/// label white on its white platter.
private struct CancelRequestConfirmation: ViewModifier {
    @Binding var target: MyRequestsModel.CancelTarget?
    let confirm: (MyRequestsModel.CancelTarget) -> Void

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
            message: "Your request for \(item?.item.request.title ?? "") will be withdrawn.",
            buttons: [
                .cancel("Keep Request"),
                .destructive("Cancel Request") { if let item { confirm(item) } },
            ]
        )
        #else
        content.confirmationDialog(
            "Cancel Request?", isPresented: isPresented, titleVisibility: .visible, presenting: target
        ) { item in
            Button("Cancel Request", role: .destructive) { confirm(item) }
            Button("Keep Request", role: .cancel) {}
        } message: { item in
            Text("Your request for \(item.item.request.title) will be withdrawn.")
        }
        #endif
    }
}
